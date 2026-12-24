import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui show Gradient;
import 'dart:ui' show BlurStyle, ImageFilter, MaskFilter, lerpDouble;

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart' show SynchronousFuture, TargetPlatform, ValueListenable;
import 'package:flutter/material.dart';
import 'poly_liquid_loader.dart' show PolyLiquidLoader;
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart' show LoopMode;
import 'package:path_provider/path_provider.dart';

import 'album_page.dart';
import 'ambient_pulse.dart';
import 'anim_settings.dart';
import 'api.dart';
import 'app_gradient.dart';
import 'art.dart';
import 'artist_avatars.dart';
import 'artist_page.dart';
import 'audio.dart';
import 'color_pipette.dart' show appScreenBoundaryKey, screenPipetteArmed;
import 'confirm_dialog.dart';
import 'desktop/desktop_history_view.dart' show resetDesktopHistoryMemoryCache;
import 'desktop/desktop_home_view.dart' show resetDesktopHomeMemoryCache;
import 'desktop/desktop_library_view.dart' show resetDesktopLibraryMemoryCache;
import 'desktop/desktop_profile_view.dart' show resetDesktopProfileMemoryCache;
import 'desktop/desktop_shell.dart';
import 'desktop/desktop_week_view.dart' show resetDesktopWeekMemoryCache;
import 'desktop/poly_connect.dart';
import 'desktop/soloist.dart';
import 'desktop/updater.dart';
import 'desktop/win_just_audio.dart';
import 'desktop/win_platform_service.dart';
import 'http_proxy.dart';
import 'i18n.dart';
import 'lava_glass.dart';
import 'library_page.dart';
import 'marquee.dart';
import 'notifications.dart';
import 'offline_manager.dart';
import 'player_extras.dart';
import 'profile_page.dart';
import 'responsive.dart';
import 'selection.dart';
import 'flow_surface.dart'
    show
        FlowPlasmaTarget,
        FlowSurfaceCanvas,
        FlowSurfaceMode,
        FlowTrackRowHighlight,
        kFlowSpectralColors;
import 'poly_minimal_icons.dart' show PolyIconKind, PolyMinimalIcon;
import 'settings_page.dart';
import 'smart_wave.dart';
import 'spotify_mode.dart';
import 'social.dart';
import 'src/rust/api/core.dart';
import 'src/rust/api/library.dart';
import 'src/rust/frb_generated.dart';
import 'stats_tiles.dart' show artistAvatarLookup;
import 'sync.dart';
import 'theme.dart';
import 'together.dart';
import 'wave_collections.dart' show clearDailyMixMemoryCache;
import 'wave_sheet.dart';
import 'ws_client.dart';

late PolyAudioHandler audio;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initSystemHttpProxy();
  final sw = startupClock..start();
  final marks = <String>[];
  Future<T> timed<T>(String name, Future<T> f) => f.then((v) {
        marks.add('$name ${sw.elapsedMilliseconds}');
        return v;
      });
  await timed('rust', RustLib.init());
  registerWindowsJustAudio();
  // Wire session hooks before restoring session so early 401/account switches are safe.
  onResetUiMemoryCaches = _resetAllUiMemoryCaches;
  wireAccountSyncHooks();
  // Independent steps run side by side; only the library waits for its folder.
  await Future.wait([
    timed('proxy', start()),
    timed('account', Api.instance.restore()),
    timed('library', () async {
      final support = (await getApplicationSupportDirectory()).path;
        await initLibrary(dataDir: support);
        await setOfflineDir(dir: '$support/offline');
      await loadSettings();
    }()),
    timed(
      'audio',
      AudioService.init(
        builder: PolyAudioHandler.new,
        config: const AudioServiceConfig(
        ),
      ).then((h) => audio = h),
    ),
  ]);
  artistAvatarLookup = lookupArtistAvatar;
  final restoredId = Api.instance.signedIn ? (Api.instance.account.value?.id ?? 0) : 0;
  await Future.wait<void>([
    getSetting(key: 'audio_fade').then((v) {
      audio.fadeSec = int.tryParse(v ?? '') ?? 0;
    }).catchError((_) {}),
    audio.loadAudioSettings(),
    initWaveSettings(),
    if (restoredId > 0) ensureLocalAccountOwnership(restoredId),
  ]);
  await SoloistService.instance.init().catchError((_) {});
  spotifyActive.addListener(() {
    resetDesktopHomeMemoryCache();
    clearTrackAlbumCache();
    clearLocalWaveCandidatePool();
    clearDailyMixMemoryCache();
  });
  await initSpotifyMode((await getApplicationSupportDirectory()).path).catchError((_) {});
  // Hydrate saved playback asynchronously so up to 51 FFI track reconstructions don't block first frame.
  unawaited(timed('restore_playback', audio.restoreLastPlayback()).catchError((_) {}));
  unawaited(OfflineManager.instance.init());
  startupReport = marks.join(' · ');
  WidgetsBinding.instance.addPostFrameCallback((_) => startupReport = '$startupReport · quadro ${sw.elapsedMilliseconds}');
  _startSync();
  _startPresence();
  WidgetsBinding.instance.addObserver(_playbackLifecycleObserver);
  unawaited(WinPlatformService.instance.init());
  unawaited(PolyConnectService.instance.init());
  configureArtCache();
  runApp(const PolyApp());
  // The audio handler lives outside the widget tree; give it a messenger so it
  // can show snackbars (e.g. «Faixa indisponível — pulando») on playback errors.
  WidgetsBinding.instance.addPostFrameCallback((_) {
    final ctx = rootContext;
    if (ctx != null) audio.messenger = ScaffoldMessenger.of(ctx);
  });
  unawaited(_autoUpdate());
  Timer.periodic(const Duration(hours: 6), (_) => _autoUpdate());
}

bool _updateAnnounced = false;

Future<void> _autoUpdate() async {
  if (_updateAnnounced || await checkForUpdate() != UpdateResult.installed) return;
  final ctx = rootContext;
  if (ctx == null || !ctx.mounted) return;
  _updateAnnounced = true;
  ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content: Text(tr('Atualização instalada. Reabra o Waveform para usar.'))));
}

class _PlaybackLifecycleObserver with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      try {
        unawaited(audio.flushPlaybackState().catchError((_) {}));
      } catch (_) {}
    }
  }
}

final _playbackLifecycleObserver = _PlaybackLifecycleObserver();

/// How long the last start took, step by step (ms since main), shown in Settings.
String startupReport = '';
final startupClock = Stopwatch();

/// Root navigator, for services that open pages without a context.
final GlobalKey<NavigatorState> appNavigatorKey = GlobalKey<NavigatorState>();

/// A context that survives the whole app lifetime, for services that need to
/// reach the root ScaffoldMessenger (the audio handler is not a widget).
BuildContext? rootContext;

/// «Online» / «Ouvindo …» for friends: a ping every 90 s while the app is open or
/// playing, and on every track change. Incognito sends no track.
void _startPresence() {
  Map<String, dynamic>? playing() {
    final t = audio.current;
    if (t == null || !audio.player.playing || incognitoOn.value) return null;
    final art = t.artwork;
    final safeId = t.source == 'local' ? 'local' : t.id;
    return {'source': t.source, 'id': safeId, 'title': t.title, 'artist': t.artist, 'artwork': art != null && art.startsWith('https://') ? art : null};
  }

  Future<void> ping() async {
    if (!Api.instance.signedIn) return;
    final lc = WidgetsBinding.instance.lifecycleState;
    final open = WinPlatformService.instance.isWindowVisible &&
            (lc == null ||
                lc == AppLifecycleState.resumed ||
                lc == AppLifecycleState.inactive);
    if (!open && !audio.player.playing) return;
    try {
      await Api.instance.presence(playing());
    } catch (_) {}
  }

  String? last;
  audio.mediaItem.listen((m) {
    if (m?.id == last) return;
    last = m?.id;
    ping();
  });
  audio.player.playingStream.distinct().listen((_) => ping());
  WinPlatformService.instance.hiddenToTray.addListener(() {
      if (!WinPlatformService.instance.hiddenToTray.value) {
        ping();
      }
    });
  Timer.periodic(const Duration(seconds: 90), (_) => ping());
  ping();
}

void _resetAllUiMemoryCaches() {
  unreadNotifications.value = 0;
  clearArtistAvatarsCache();
  invalidateProfileCache();
  resetOwnProfileMemoryCache();
  resetDesktopProfileMemoryCache();
  resetLibraryMemoryCaches();
  resetDesktopHomeMemoryCache();
  resetDesktopLibraryMemoryCache();
  resetDesktopHistoryMemoryCache();
  resetDesktopWeekMemoryCache();
  OfflineManager.instance.resetForAccountSwitch();
}

/// Account sync: instant push/pull via WebSocket + reactive local hooks, plus a
/// 10-minute fallback poll; screens reload when a sync changed something.
void _startSync() {
  onResetUiMemoryCaches = _resetAllUiMemoryCaches;
  ensureSyncHooks();
  WsClient.instance.isAudioPlaying = () => audio.player.playing;
  WsClient.instance.start();
  var wasIn = Api.instance.signedIn;
  var prevAccountId = Api.instance.account.value?.id ?? 0;
  void run() => syncNow().catchError((_) {});
  void onLocalMutation() {
    if (!isApplyingRemote) scheduleSync();
  }

  void teardownSession({required bool reconnectWs}) {
    cancelScheduledSync();
    WsClient.instance.disconnect();
    if (Together.instance.active) {
      unawaited(Together.instance.leave());
    }
    _resetAllUiMemoryCaches();
    unawaited(audio.stop().catchError((_) {}));
    unawaited(audio.clearLastPlayback().catchError((_) {}));
    waveBans.value = const [];
    waveStreak.value = const WaveStreakState();
    if (reconnectWs) {
      unawaited(WsClient.instance.connect());
    }
  }

  Api.instance.account.addListener(() {
    final nowIn = Api.instance.signedIn;
    final curId = Api.instance.account.value?.id ?? 0;
    final switchedAccount =
        nowIn && wasIn && curId > 0 && prevAccountId > 0 && curId != prevAccountId;
    if (switchedAccount) {
      teardownSession(reconnectWs: true);
    }
    if ((nowIn && !wasIn) || switchedAccount) {
      run();
      refreshWaveState();
    }
    if (!nowIn && wasIn) {
      teardownSession(reconnectWs: false);
    }
    wasIn = nowIn;
    prevAccountId = nowIn ? curId : 0;
  });
  favoritesVersion.addListener(onLocalMutation);
  playlistsVersion.addListener(onLocalMutation);
  profileVersion.addListener(onLocalMutation);
  syncVersion.addListener(() {
    runApplyingRemoteSync(() {
      favoritesVersion.value++;
      playlistsVersion.value++;
      profileVersion.value++;
    });
  });
  if (wasIn) {
    run();
  }
  Timer.periodic(const Duration(minutes: 10), (_) => run());
}

class _InstantPageTransitionsBuilder extends PageTransitionsBuilder {
  const _InstantPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) =>
      child;
}

const PageTransitionsTheme _instantPageTransitionsTheme = PageTransitionsTheme(
  builders: {
    TargetPlatform.windows: _InstantPageTransitionsBuilder(),
  },
);

class PolyApp extends StatelessWidget {
  const PolyApp({super.key});
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: Listenable.merge([
          appLang,
          themePreset,
          themeAccent,
          appGradient,
          animQuality,
        ]),
        builder: (context, _) {
          final lang = appLang.value;
          final preset = themePreset.value;
          final accent = themeAccent.value;
          final grad = appGradient.value;
          final quality = animQuality.value;
          final base = resolveAppTheme(
            presetId: preset,
            accentId: accent,
            wallpaperSeedColor: wallpaperSeed,
          );
          final useGlass = grad.on || (grad.mode == 'track');
          var theme = useGlass ? glassTheme(base, vivid: grad.vivid) : base;
          if (quality == AnimationQuality.off) {
            theme = theme.copyWith(
              pageTransitionsTheme: _instantPageTransitionsTheme,
            );
          }
          return MaterialApp(
            key: ValueKey(lang),
            navigatorKey: appNavigatorKey,
            title: 'Waveform',
            debugShowCheckedModeBanner: false,
            // With the gradient on, the pages are see-through and it shows behind them all.
            theme: theme,
            // Signing in is optional for now: the account page still offers it.
            home: ValueListenableBuilder<Account?>(
              valueListenable: Api.instance.account,
              builder: (context, _, _) {
                final shellKey = ValueKey('shell_gen_${Api.instance.sessionGeneration}');
                return DesktopShell(key: shellKey);
              },
            ),
            builder: (context, child) {
              rootContext = context;
              try {
                final m = ScaffoldMessenger.maybeOf(context);
                if (m != null) audio.messenger = m;
              } catch (_) {}
              Widget body = ClampedTextScale.app(
                child: _Fit(
                  child: _PipetteBoundaryHost(
                    child: GradientBackdrop(child: child!),
                  ),
                ),
              );
              if (quality == AnimationQuality.off) {
                final mq = MediaQuery.of(context);
                if (!mq.disableAnimations) {
                  body = MediaQuery(
                    data: mq.copyWith(disableAnimations: true),
                    child: body,
                  );
                }
              }
              return body;
            },
          );
        },
      );
}

class _PipetteBoundaryHost extends StatefulWidget {
  const _PipetteBoundaryHost({required this.child});
  final Widget child;

  @override
  State<_PipetteBoundaryHost> createState() => _PipetteBoundaryHostState();
}

class _PipetteBoundaryHostState extends State<_PipetteBoundaryHost> {
  final GlobalKey _childKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: screenPipetteArmed,
      builder: (context, armed, c) => armed
          ? RepaintBoundary(key: appScreenBoundaryKey, child: c!)
          : c!,
      child: KeyedSubtree(key: _childKey, child: widget.child),
    );
  }
}

/// Wide screens (an unfolded foldable, a tablet, landscape): the app stays a
/// phone-like column in the middle instead of stretching lists and covers edge to edge.
class _Fit extends StatelessWidget {
  const _Fit({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    return child;
  }
}

/// Live 0..1 progress of the full-screen mobile player curtain so the underlying
/// [Shell] curved-bottom card smoothly glides upward into the frosted top curtain
/// (Image 1) and slides right back down into the MiniPlayer cradle (Image 2).
final ValueNotifier<double> playerSheetOpenProgress = ValueNotifier<double>(0.0);
int _activePlayerSheetToken = 0;

const double _kCurtainBottomRadius = 34.0;
const double _kCurtainExtraHeight = 56.0;
const Color _kPlayerDockBg = Color(0xFF08090C);

class _PlayerSheetTransitionHost extends StatefulWidget {
  const _PlayerSheetTransitionHost({
    required this.animation,
    required this.dragOffset,
    required this.travelDistance,
    required this.child,
  });

  final Animation<double> animation;
  final ValueListenable<double> dragOffset;
  final double travelDistance;
  final Widget child;

  @override
  State<_PlayerSheetTransitionHost> createState() =>
      _PlayerSheetTransitionHostState();
}

class _PlayerSheetTransitionHostState extends State<_PlayerSheetTransitionHost> {
  late final int _token;

  @override
  void initState() {
    super.initState();
    _token = ++_activePlayerSheetToken;
    widget.animation.addListener(_sync);
    widget.dragOffset.addListener(_sync);
    _sync();
  }

  @override
  void didUpdateWidget(covariant _PlayerSheetTransitionHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      oldWidget.animation.removeListener(_sync);
      widget.animation.addListener(_sync);
    }
    if (oldWidget.dragOffset != widget.dragOffset) {
      oldWidget.dragOffset.removeListener(_sync);
      widget.dragOffset.addListener(_sync);
    }
    _sync();
  }

  void _sync() {
    if (_activePlayerSheetToken != _token) return;
    final open = widget.animation.value.clamp(0.0, 1.0);
    final travel = math.max(1.0, widget.travelDistance);
    final dragFrac = (widget.dragOffset.value / travel).clamp(0.0, 1.0);
    final next = (open * (1.0 - dragFrac)).clamp(0.0, 1.0);
    if ((playerSheetOpenProgress.value - next).abs() > 0.0005) {
      playerSheetOpenProgress.value = next;
    }
  }

  @override
  void dispose() {
    widget.animation.removeListener(_sync);
    widget.dragOffset.removeListener(_sync);
    final tok = _token;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_activePlayerSheetToken == tok) {
        playerSheetOpenProgress.value = 0.0;
      }
    });
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _PlayerSheetRoute extends PageRouteBuilder<void> {
  _PlayerSheetRoute({
    required this.dragProgress,
    required this.dragOffset,
    required super.pageBuilder,
    required super.transitionsBuilder,
  }) : super(
          opaque: false,
          barrierDismissible: false,
          transitionDuration: const Duration(milliseconds: 420),
          reverseTransitionDuration: const Duration(milliseconds: 320),
        );

  final ValueNotifier<double> dragProgress;
  final ValueNotifier<double> dragOffset;

  @override
  void dispose() {
    dragProgress.dispose();
    dragOffset.dispose();
    super.dispose();
  }
}

void _dismissKeyboardAndFocus() {
  FocusManager.instance.primaryFocus?.unfocus();
  unawaited(
    SystemChannels.textInput
        .invokeMethod<void>('TextInput.hide')
        .catchError((_) {}),
  );
}

/// Full-screen mobile player route: the curved-bottom app card glides upward
/// into a refined top swipe-down pill while the pitch-black player rises
/// seamlessly underneath it and the cover art morphs via Hero.
Future<void> openPlayer(BuildContext context, {int initialTab = 0}) {
  _dismissKeyboardAndFocus();
  final dragProgress = ValueNotifier<double>(0.0);
  final dragOffset = ValueNotifier<double>(0.0);
  return Navigator.of(context)
      .push<void>(
        _PlayerSheetRoute(
          dragProgress: dragProgress,
          dragOffset: dragOffset,
          pageBuilder: (ctx, anim, secAnim) => PopScope(
            onPopInvokedWithResult: (didPop, _) {
              if (didPop) {
                _dismissKeyboardAndFocus();
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  _dismissKeyboardAndFocus();
                });
              }
            },
            child: PlayerPage(
              dragProgress: dragProgress,
              dragOffset: dragOffset,
              initialTab: initialTab,
            ),
          ),
          transitionsBuilder: (ctx, anim, secAnim, child) {
            final mq = MediaQuery.of(ctx);
            final size = mq.size;
            final isTallPortrait = size.width <= size.height && size.height >= 640;
            final curved = CurvedAnimation(
              parent: anim,
              curve: const Cubic(0.18, 1.0, 0.28, 1.0),
              reverseCurve: const Cubic(0.22, 1.0, 0.36, 1.0),
            );

            if (!isTallPortrait) {
              final fade = CurvedAnimation(
                parent: anim,
                curve: const Interval(0.0, 0.6, curve: Curves.easeOutCubic),
                reverseCurve: Curves.easeInCubic,
              );
              return FadeTransition(
                opacity: fade,
                child: SlideTransition(
                  position: Tween<Offset>(
                    begin: const Offset(0, 0.12),
                    end: Offset.zero,
                  ).animate(curved),
                  child: child,
                ),
              );
            }

            final curtainH = mq.padding.top + _kCurtainExtraHeight;
            final miniH = 90.0 + 66.0 + mq.padding.bottom;
            final collapsedBottomY =
                math.max(curtainH + 120.0, size.height - miniH);
            final travel = math.max(1.0, collapsedBottomY - curtainH);

            return _PlayerSheetTransitionHost(
              animation: curved,
              dragOffset: dragOffset,
              travelDistance: travel,
              child: AnimatedBuilder(
                animation: Listenable.merge([curved, dragOffset]),
                builder: (context, _) {
                  final open = curved.value.clamp(0.0, 1.0);
                  final dragFrac = (dragOffset.value / travel).clamp(0.0, 1.0);
                  final p = (open * (1.0 - dragFrac)).clamp(0.0, 1.0);
                  final curtainY = lerpDouble(collapsedBottomY, curtainH, p)!;
                  final playerOffsetY = curtainY - curtainH;
                  // Top pill & subtle top scrim ramp in smoothly only near
                  // full expansion (p: 0.72..1.0).
                  final frost = ((p - 0.72) / 0.28).clamp(0.0, 1.0);
                  final sheetOpacity = (p / 0.12).clamp(0.0, 1.0);
                  // Smoothly release top clip to 0 as player reaches full height
                  // so the dark player backdrop extends seamlessly behind the
                  // status bar with no bright grey slab.
                  final rawClipTop = (curtainY - _kCurtainBottomRadius - 2.0)
                      .clamp(0.0, size.height);
                  final clipTop = lerpDouble(rawClipTop, 0.0, frost)!;

                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      // Layer 0: Pitch-black full player gliding smoothly
                      // underneath the receding app screen.
                      ClipRect(
                        clipper: _TopClipper(clipTop),
                        child: Opacity(
                          opacity: sheetOpacity,
                          child: Transform.translate(
                            offset: Offset(0, playerOffsetY),
                            child: child,
                          ),
                        ),
                      ),
                      // Layer 1: Subtle top gradient scrim + centered compact
                      // smoked frosted pill ("Swipe down to hide").
                      _PlayerTopPeekCard(
                        curtainHeight: curtainY,
                        frostAmount: frost,
                        openAmount: open,
                        dragAmount: dragFrac,
                        onTapDismiss: () {
                          _dismissKeyboardAndFocus();
                          Navigator.of(ctx).maybePop();
                        },
                      ),
                    ],
                  );
                },
              ),
            );
          },
        ),
      )
      .whenComplete(() {
        _dismissKeyboardAndFocus();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _dismissKeyboardAndFocus();
        });
      });
}

class _TopClipper extends CustomClipper<Rect> {
  const _TopClipper(this.top);
  final double top;

  @override
  Rect getClip(Size size) =>
      Rect.fromLTRB(0, top, size.width, size.height + 1200);

  @override
  bool shouldReclip(covariant _TopClipper oldClipper) =>
      (oldClipper.top - top).abs() > 0.25;
}

final Map<String, Color> _ambientGlowCache = <String, Color>{};
final Map<String, Future<Color?>> _ambientGlowInFlight = <String, Future<Color?>>{};

Color? peekAmbientCoverGlow(String? url) => url == null ? null : _ambientGlowCache[url];

bool _canLoadBackdropArtUrl(String? url) {
  if (url == null || url.isEmpty) return false;
  return url.startsWith('https://') ||
      url.startsWith('http://') ||
      url.startsWith('file://') ||
      url.startsWith('/avatars/');
}

/// Extracts and caches a vivid dark ambient glow color from [url] (no-op in headless widget tests).
Future<Color?> resolveAmbientCoverGlow(String url) {
  final cached = _ambientGlowCache[url];
  if (cached != null) return SynchronousFuture<Color?>(cached);
  if (!_canLoadBackdropArtUrl(url) || WidgetsBinding.instance.runtimeType.toString().contains('Test')) {
    return SynchronousFuture<Color?>(null);
  }
  return _ambientGlowInFlight.putIfAbsent(url, () async {
    try {
      final scheme = await ColorScheme.fromImageProvider(
        provider: artProvider(url, size: 48),
        brightness: Brightness.dark,
        dynamicSchemeVariant: DynamicSchemeVariant.vibrant,
      );
      final vivid = Color.lerp(scheme.primaryContainer, scheme.primary, 0.34)!;
      if (_ambientGlowCache.length >= 64) {
        _ambientGlowCache.remove(_ambientGlowCache.keys.first);
      }
      _ambientGlowCache[url] = vivid;
      return vivid;
    } catch (_) {
      return null;
    } finally {
      _ambientGlowInFlight.remove(url);
    }
  });
}

String greeting() {
  final h = DateTime.now().hour;
  return h < 5 ? tr('Boa madrugada') : h < 12 ? tr('Bom dia') : h < 18 ? tr('Boa tarde') : tr('Boa noite');
}

/// A core error as a short line for people: the raw text carries request URLs
/// (with the SoundCloud client_id) and Rust wrapper names.
String friendlyError(Object e) {
  final m = '$e';
  final lower = m.toLowerCase();
  if (lower.contains('nada encontrado')) return tr('Nada encontrado');
  if (RegExp(r'\b429\b').hasMatch(lower) ||
      lower.contains('muitas solicitações')) {
    return tr('O Spotify limitou as solicitações temporariamente — espere um minuto e tente de novo');
  }
  if (lower.contains('bloqueio geográfico') ||
      lower.contains('indisponível na sua rede') ||
      RegExp(r'\b(403|451)\b').hasMatch(lower)) {
    return tr('O Spotify não está disponível na sua rede — entre na conta para buscar pelo servidor ou ligue a VPN');
  }
  if (RegExp(r'error sending request|network|timed out|connect|dns|sem rede|tempo esgotado', caseSensitive: false).hasMatch(m)) {
    return tr('Sem conexão com o serviço — verifique a internet e tente de novo');
  }
  return tr('Algo deu errado — tente de novo');
}

// ───────────────────────────────────────── animated equalizer indicator for active track
class _NowPlayingBars extends StatefulWidget {
  const _NowPlayingBars();
  @override
  State<_NowPlayingBars> createState() => _NowPlayingBarsState();
}

class _NowPlayingBarsState extends State<_NowPlayingBars> {
  final ValueNotifier<double> _phase = ValueNotifier<double>(0.0);
  StreamSubscription<bool>? _sub;
  bool _playing = false;

  @override
  void initState() {
    super.initState();
    _playing = audio.playbackState.valueOrNull?.playing ?? audio.player.playing;
    _sub = audio.playbackState.map((s) => s.playing).distinct().listen((p) {
      if (!mounted) return;
      setState(() => _playing = p);
      _syncPulse();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncPulse();
  }

  void _onPulse() {
    if (!mounted || !_playing) return;
    _phase.value = (_phase.value + AmbientPulse.instance.lastDtSec / 0.85) % 1.0;
  }

  void _syncPulse() {
    if (!mounted) return;
    final animOk = !AmbientPulse.isWidgetTest &&
        !MediaQuery.disableAnimationsOf(context) &&
        TickerMode.valuesOf(context).enabled;
    if (_playing && animOk) {
      AmbientPulse.instance.subscribe(_onPulse, highRate: true);
    } else {
      AmbientPulse.instance.unsubscribe(_onPulse);
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    AmbientPulse.instance.unsubscribe(_onPulse);
    _phase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
        child: CustomPaint(
          size: const Size(14.6, 16),
          painter: _NowPlayingBarsPainter(
            phase: _phase,
            playing: _playing,
          ),
        ),
      );
}

class _NowPlayingBarsPainter extends CustomPainter {
  _NowPlayingBarsPainter({required this.phase, required this.playing})
      : super(repaint: phase);

  final ValueNotifier<double> phase;
  final bool playing;

  static const double _barW = 3.2;
  static const double _gap = 2.5;
  static const _offsets = <double>[0.0, 2.1, 4.2];
  static const _idles = <double>[0.35, 0.65, 0.42];

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = Colors.white;
    final t = phase.value * 2 * math.pi;
    for (var i = 0; i < 3; i++) {
      final frac = playing
          ? (0.30 + 0.70 * (0.5 + 0.5 * math.sin(t + _offsets[i])))
          : _idles[i];
      final h = size.height * frac;
      final x = i * (_barW + _gap);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, size.height - h, _barW, h),
          const Radius.circular(2),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _NowPlayingBarsPainter oldDelegate) =>
      oldDelegate.playing != playing || oldDelegate.phase != phase;
}

/// Returns a reordered copy of [tracks] moving the element at [from] to [to],
/// or `null` when either index is out of bounds or unchanged.
List<Track>? reorderTrackList(List<Track> tracks, int from, int to) {
  if (from < 0 || from >= tracks.length || to < 0 || to >= tracks.length || from == to) {
    return null;
  }
  final list = List<Track>.of(tracks);
  final moved = list.removeAt(from);
  list.insert(to, moved);
  return list;
}

/// Sliver wrapper around [SliverReorderableList] that cancels any in-flight
/// drag if its subtree's [TickerMode] is disabled (e.g., tab switch), ensuring
/// drag overlay entries can never freeze on screen.
class _SafeSliverReorderableTrackList extends StatefulWidget {
  const _SafeSliverReorderableTrackList({
    required this.itemCount,
    required this.itemExtent,
    required this.itemBuilder,
    required this.onReorderItem,
    required this.proxyDecorator,
    this.onReorderStart,
  });

  final int itemCount;
  final double itemExtent;
  final IndexedWidgetBuilder itemBuilder;
  final ReorderCallback onReorderItem;
  final ReorderItemProxyDecorator proxyDecorator;
  final void Function(int index)? onReorderStart;

  @override
  State<_SafeSliverReorderableTrackList> createState() =>
      _SafeSliverReorderableTrackListState();
}

class _SafeSliverReorderableTrackListState
    extends State<_SafeSliverReorderableTrackList> {
  final GlobalKey<SliverReorderableListState> _listKey =
      GlobalKey<SliverReorderableListState>();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!TickerMode.valuesOf(context).enabled) {
      _listKey.currentState?.cancelReorder();
    }
  }

  @override
  Widget build(BuildContext context) {
    return SliverReorderableList(
      key: _listKey,
      itemCount: widget.itemCount,
      itemExtent: widget.itemExtent,
      onReorderStart: widget.onReorderStart,
      onReorderItem: widget.onReorderItem,
      proxyDecorator: widget.proxyDecorator,
      itemBuilder: widget.itemBuilder,
    );
  }
}

// ───────────────────────────────────────── grouped track list (M3E list group)
class TrackGroup extends StatelessWidget {
  const TrackGroup({
    super.key,
    required this.tracks,
    this.onPlay,
    this.onRemove,
    this.removeLabel,
    this.selection,
    this.onReorder,
    this.sliver = false,
    this.itemWrapper,
  });
  final List<Track> tracks;
  /// Multi-select: hold a track to pick it, then taps pick more.
  final TrackSelection? selection;
  /// Adds «remove» to the ⋮ menu (a playlist, favorites).
  final void Function(int index)? onRemove;
  final String? removeLabel;
  /// Instead of starting a new queue (e.g. jump inside the current one).
  final void Function(int index)? onPlay;
  /// Drag-to-reorder: called with the new list when the user drops a track.
  final void Function(List<Track>)? onReorder;
  /// A lazy SliverList for long lists (a 500-track playlist built every row at once
  /// and rebuilt them all on each track change); put it in a CustomScrollView.
  final bool sliver;
  /// Optional wrapper around each built row (e.g. desktop entrance cascade).
  final Widget Function(int index, Widget child)? itemWrapper;
  @override
  Widget build(BuildContext context) {
    final sel = selection;
    if (sel == null) return _build(context);
    return ListenableBuilder(listenable: sel, builder: (context, _) => _build(context));
  }

  Widget _build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    final layout = ScreenLayout.of(context);
    final sel = selection;
    final picking = sel?.active ?? false;
    final reorderable = onReorder != null && !picking;
    final useSliverReorder = sliver && reorderable && tracks.length > 1;
    final dragW = (layout.width - layout.horizontalPadding * 2).clamp(200.0, 680.0);
    Widget row(int i, MediaItem? cur) => Padding(
          padding: const EdgeInsets.only(bottom: 3),
          child: reorderable && !useSliverReorder
              ? DragTarget<int>(
                  onWillAcceptWithDetails: (d) =>
                      d.data >= 0 && d.data < tracks.length && d.data != i,
                  onAcceptWithDetails: (d) {
                    final next = reorderTrackList(tracks, d.data, i);
                    if (next == null) return;
                    try {
                      onReorder!(next);
                    } catch (_) {}
                  },
                  builder: (context, candidates, _) => Stack(
                    clipBehavior: Clip.none,
                    children: [
                      _tile(
                        context,
                        i,
                        cur,
                        picking,
                        s,
                        layout,
                        reorderIndex: i,
                        dragFeedbackWidth: dragW,
                        useSliverReorderHandle: false,
                      ),
                      if (candidates.isNotEmpty)
                        Positioned(
                          left: 12,
                          right: 12,
                          top: -2,
                          child: IgnorePointer(
                            child: Container(
                              height: 3,
                              decoration: BoxDecoration(
                                color: s.primary,
                                borderRadius: BorderRadius.circular(999),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                )
              : _tile(
                  context,
                  i,
                  cur,
                  picking,
                  s,
                  layout,
                  reorderIndex: useSliverReorder ? i : null,
                  useSliverReorderHandle: useSliverReorder,
                ),
        );
    Widget wrappedRow(int i, MediaItem? cur) {
      final built = row(i, cur);
      return itemWrapper != null ? itemWrapper!(i, built) : built;
    }

    PolyAudioHandler? handler;
    try {
      handler = audio;
    } catch (_) {
      handler = null;
    }

    final artDim = layout.isFoldCover ? 44.0 : (layout.isUltraCompact ? 48.0 : 52.0);
    final ts = MediaQuery.textScalerOf(context);
    final textColH = (ts.scale(15.0) + ts.scale(13.0)) * 1.42 + 4.0;
    final rowExtent = (math.max(artDim, textColH) + 19.0).ceilToDouble();
    final flowProxy = isFlowSurfacePreset();

    Widget buildList(MediaItem? cur) => useSliverReorder
        ? _SafeSliverReorderableTrackList(
            itemExtent: rowExtent,
            itemCount: tracks.length,
            onReorderStart: (_) => HapticFeedback.selectionClick(),
            onReorderItem: (oldIndex, newIndex) {
              final next = reorderTrackList(tracks, oldIndex, newIndex);
              if (next == null) return;
              try {
                onReorder!(next);
              } catch (_) {}
            },
            proxyDecorator: (child, _, animation) => AnimatedBuilder(
              animation: animation,
              builder: (context, child) {
                final t = Curves.easeOutCubic.transform(animation.value);
                return Material(
                  color: Colors.transparent,
                  elevation: 8 * t,
                  shadowColor: Colors.black.withValues(alpha: 0.32),
                  borderRadius: BorderRadius.circular(flowProxy ? 6 : 20),
                  clipBehavior: Clip.antiAlias,
                  child: child,
                );
              },
              child: child,
            ),
            itemBuilder: (context, i) => KeyedSubtree(
              key: ValueKey<String>(
                'tg_${tracks[i].source}_${tracks[i].id}_$i',
              ),
              child: wrappedRow(i, cur),
            ),
          )
        : (sliver
            ? SliverFixedExtentList.builder(
                itemExtent: rowExtent,
                itemCount: tracks.length,
                addAutomaticKeepAlives: false,
                addRepaintBoundaries: true,
                itemBuilder: (context, i) => wrappedRow(i, cur),
              )
            : Column(children: [for (var i = 0; i < tracks.length; i++) wrappedRow(i, cur)]));

    if (handler == null) {
      return buildList(null);
    }
    return StreamBuilder<MediaItem?>(
      stream: handler.mediaItem,
      initialData: handler.mediaItem.valueOrNull,
      builder: (context, cur) => buildList(cur.data),
    );
  }

  static String _fmtDur(double sec) {
    final total = sec.round();
    if (total <= 0) return '';
    return '${total ~/ 60}:${(total % 60).toString().padLeft(2, '0')}';
  }

  Widget _tile(
    BuildContext context,
    int i,
    MediaItem? cur,
    bool picking,
    ColorScheme s,
    ScreenLayout layout, {
    int? reorderIndex,
    double? dragFeedbackWidth,
    bool inDragFeedback = false,
    bool useSliverReorderHandle = false,
  }) {
    final t = tracks[i];
    final isCurrent = cur?.id == t.url;
    final isSelected = selection?.has(t) == true;
    final flow = isFlowSurfacePreset();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final flowInk = isDark ? const Color(0xFFF6F6F8) : const Color(0xFF101012);
    final artDim = layout.isFoldCover ? 44.0 : (layout.isUltraCompact ? 48.0 : 52.0);
    final artRadius = flow ? 7.0 : 14.0;
    final trailingDim = layout.isUltraCompact ? 36.0 : 40.0;
    final showHandle = reorderIndex != null && !picking && !inDragFeedback && tracks.length > 1;
    final showDur = !picking && !showHandle && t.durationSec > 0 && !layout.isFoldCover;
    final radius = flow
        ? BorderRadius.circular(6)
        : (inDragFeedback
            ? BorderRadius.circular(20)
            : BorderRadius.vertical(
                top: Radius.circular(i == 0 ? 24 : 6),
                bottom: Radius.circular(i == tracks.length - 1 ? 24 : 6),
              ));
    final handleWidget = SizedBox(
      width: 32,
      height: 48,
      child: ColoredBox(
        color: Colors.transparent,
        child: Center(
          child: Icon(
            Icons.drag_handle_rounded,
            size: 20,
            color: s.onSurfaceVariant.withValues(alpha: 0.72),
          ),
        ),
      ),
    );
    final leadingArt = isSelected
        ? Stack(children: [
            _Art(t.artwork, artDim, artRadius),
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: (flow ? flowInk : s.tertiary).withValues(alpha: .55),
                  borderRadius: BorderRadius.circular(artRadius),
                ),
                child: Icon(
                  Icons.check_rounded,
                  color: flow
                      ? (isDark ? const Color(0xFF050506) : const Color(0xFFF4F3EE))
                      : s.onTertiary,
                  size: artDim * 0.56,
                ),
              ),
            ),
          ])
        : isCurrent
            ? Stack(alignment: Alignment.center, children: [
                _Art(t.artwork, artDim, artRadius),
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: .44),
                      borderRadius: BorderRadius.circular(artRadius),
                    ),
                  ),
                ),
                const _NowPlayingBars(),
              ])
            : _Art(t.artwork, artDim, artRadius);

    final innerTile = Material(
      color: flow
          ? (isSelected
              ? flowInk.withValues(alpha: isDark ? 0.10 : 0.08)
              : Colors.transparent)
          : (isSelected
              ? s.tertiaryContainer
              : isCurrent
                  ? s.secondaryContainer
                  : s.surfaceContainer),
      borderRadius: radius,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        borderRadius: radius,
        onTap: inDragFeedback
            ? null
            : () => picking
                ? selection!.toggle(t)
                : onPlay != null
                    ? onPlay!(i)
                    : audio.playList(tracks, i),
        onLongPress: (inDragFeedback || selection != null)
            ? null
            : () => _menu(context, i),
        child: Padding(
          padding: EdgeInsets.fromLTRB(layout.isFoldCover ? 8 : 10, 8, layout.isFoldCover ? 4 : 6, 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              (picking && selection != null && !inDragFeedback)
                  ? GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onVerticalDragStart: (d) {
                        HapticFeedback.selectionClick();
                        selection!.beginDragSession(context, t, d.globalPosition);
                      },
                      onVerticalDragUpdate: (d) =>
                          selection!.updateDragSession(d.globalPosition),
                      onVerticalDragEnd: (_) => selection!.endDragSession(),
                      onVerticalDragCancel: () => selection!.endDragSession(),
                      child: leadingArt,
                    )
                  : leadingArt,
              SizedBox(width: layout.isUltraCompact ? 10 : 12),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      t.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: isCurrent ? FontWeight.w800 : FontWeight.w600,
                        fontSize: 14.8,
                        color: flow
                            ? flowInk
                            : (isCurrent ? s.primary : null),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [t.artist, sourceName(t.source)].where((x) => x.isNotEmpty).join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.8,
                        color: flow
                            ? flowInk.withValues(alpha: isDark ? 0.56 : 0.58)
                            : s.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              if (showDur) ...[
                const SizedBox(width: 6),
                ClampedTextScale.chrome(
                  child: Text(
                    _fmtDur(t.durationSec),
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 12,
                      color: flow
                          ? flowInk.withValues(alpha: isDark ? 0.42 : 0.46)
                          : s.onSurfaceVariant,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
              if (showHandle)
                useSliverReorderHandle
                    ? ReorderableDragStartListener(
                        index: reorderIndex,
                        child: handleWidget,
                      )
                    : Draggable<int>(
                        data: reorderIndex,
                        axis: Axis.vertical,
                        affinity: Axis.vertical,
                        maxSimultaneousDrags: 1,
                        dragAnchorStrategy: (draggable, ctx, position) {
                          final box = ctx.findRenderObject() as RenderBox?;
                          final local = box != null
                              ? box.globalToLocal(position)
                              : Offset.zero;
                          final rightPad = layout.isFoldCover ? 4.0 : 6.0;
                          final fbW = dragFeedbackWidth ?? 320.0;
                          final handleLeftInRow =
                              (fbW - rightPad - trailingDim - 2.0 - 32.0)
                                  .clamp(0.0, fbW);
                          return Offset(handleLeftInRow + local.dx, local.dy);
                        },
                        onDragStarted: HapticFeedback.selectionClick,
                        childWhenDragging:
                            Opacity(opacity: 0.35, child: handleWidget),
                        feedback: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(20),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.28),
                                blurRadius: 18,
                                offset: const Offset(0, 6),
                              ),
                            ],
                          ),
                          child: SizedBox(
                            width: dragFeedbackWidth ?? 320,
                            child: _tile(
                              context,
                              i,
                              cur,
                              false,
                              s,
                              layout,
                              inDragFeedback: true,
                            ),
                          ),
                        ),
                        child: handleWidget,
                      ),
              const SizedBox(width: 2),
              SizedBox.square(
                dimension: trailingDim,
                child: (picking && selection != null && !inDragFeedback)
                    ? GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onVerticalDragStart: (d) {
                          HapticFeedback.selectionClick();
                          selection!.beginDragSession(context, t, d.globalPosition);
                        },
                        onVerticalDragUpdate: (d) =>
                            selection!.updateDragSession(d.globalPosition),
                        onVerticalDragEnd: (_) => selection!.endDragSession(),
                        onVerticalDragCancel: () => selection!.endDragSession(),
                        child: Center(
                          child: Icon(
                            isSelected ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                            color: flow ? flowInk : s.tertiary,
                          ),
                        ),
                      )
                    : Center(
                        child: picking
                            ? Icon(
                                isSelected ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                                color: flow ? flowInk : s.tertiary,
                              )
                            : IconButton(
                                style: layout.compactIconButtonStyle(size: trailingDim),
                                icon: Icon(
                                  flow ? Icons.more_horiz_rounded : Icons.more_vert_rounded,
                                  color: flow ? flowInk.withValues(alpha: 0.58) : null,
                                ),
                                onPressed: inDragFeedback ? null : () => _menu(context, i),
                              ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
    final tileBody = flow
        ? FlowTrackRowHighlight(
            active: isCurrent && !isSelected,
            hovered: false,
            showBottomHairline: true,
            child: innerTile,
          )
        : innerTile;
    if (inDragFeedback || selection == null) return tileBody;
    return MetaData(
      metaData: TrackSelectionRowMeta(
        selection: selection!,
        track: t,
        orderedTracks: tracks,
      ),
      behavior: HitTestBehavior.translucent,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onLongPressStart: (d) {
          HapticFeedback.selectionClick();
          selection!.beginDragSession(context, t, d.globalPosition);
        },
        onLongPressMoveUpdate: (d) =>
            selection!.updateDragSession(d.globalPosition),
        onLongPressEnd: (_) => selection!.endDragSession(),
        onLongPressCancel: () => selection!.endDragSession(),
        child: tileBody,
      ),
    );
  }
}

extension on TrackGroup {
  void _menu(BuildContext context, int i) =>
      showTrackMenu(context, tracks[i], onRemove: onRemove == null ? null : () => onRemove!(i), removeLabel: removeLabel);
}

class _Art extends StatelessWidget {
  const _Art(this.url, this.size, this.radius);
  final String? url;
  final double size, radius;
  @override
  Widget build(BuildContext context) => ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: SizedBox.square(
          dimension: size,
          child: url == null
              ? ColoredBox(color: Theme.of(context).colorScheme.primaryContainer, child: const Icon(Icons.music_note_rounded))
              : artImage(url!, size: size),
        ),
      );
}

/// Dual-layer cover art for [PlayerPage]: paints an already-cached thumbnail synchronously
/// on frame 0 (eliminating any blank flash on route open) while the high-resolution cover
/// fades in seamlessly over the top.
class _PlayerCoverArt extends StatelessWidget {
  const _PlayerCoverArt({required this.rawUrl, required this.radius});
  final String? rawUrl;
  final double radius;

  static ImageProvider _warmThumbProvider(String url) {
    final cache = PaintingBinding.instance.imageCache;
    for (final s in const <double>[240, 150, 52, 48, 44, 38]) {
      final p = artProvider(url, size: s);
      if (cache.containsKey(p)) return p;
    }
    return artProvider(url, size: 48);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final url = rawUrl;
    if (url == null || url.isEmpty) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: ColoredBox(
          color: cs.primaryContainer,
          child: const Center(child: Icon(Icons.music_note_rounded, size: 42)),
        ),
      );
    }
    final big = _bigCover(url) ?? url;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: ColoredBox(
        color: cs.surfaceContainerHigh,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Image(
              image: _warmThumbProvider(url),
              fit: BoxFit.cover,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => const SizedBox.shrink(),
            ),
            artImage(big, size: double.infinity),
          ],
        ),
      ),
    );
  }
}

/// «Selecionar tudo» in the top bar: appears when the user picks a track.
class SelectAllButton extends StatelessWidget {
  const SelectAllButton({super.key, required this.selection});
  final TrackSelection selection;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: selection,
        builder: (context, _) {
          if (!selection.active) return const SizedBox.shrink();
          final allOn = selection.allSelected;
          return IconButton(
            tooltip: allOn ? tr('Desmarcar tudo') : tr('Selecionar tudo'),
            icon: Icon(allOn ? Icons.deselect_rounded : Icons.select_all_rounded),
            onPressed: () {
              HapticFeedback.selectionClick();
              if (allOn) {
                selection.clear();
              } else {
                selection.selectAll();
              }
            },
          );
        },
      );
}

// ───────────────────────────────────────── mini player (pitch-black bottom dock)
class MiniPlayer extends StatefulWidget {
  const MiniPlayer({super.key, this.docked = false});
  final bool docked;
  @override
  State<MiniPlayer> createState() => _MiniPlayerState();
}

class _MiniPlayerState extends State<MiniPlayer> {
  double _dragX = 0.0;
  double _dragUpY = 0.0;

  @override
  Widget build(BuildContext context) {
    final layout = ScreenLayout.of(context);
    final compact = layout.isCompact || layout.isSplitOrShort;
    final ultra = layout.isFoldCover || layout.isSplitOrShort;
    final artDim = ultra ? 40.0 : (compact ? 44.0 : 48.0);
    final playDim = ultra ? 34.0 : (compact ? 36.0 : 38.0);
    final nextDim = ultra ? 32.0 : (compact ? 34.0 : 36.0);
    final hPad = layout.isFoldCover ? 10.0 : (ultra ? 12.0 : 16.0);
    final bottomInset = widget.docked ? MediaQuery.paddingOf(context).bottom : 0.0;
    return StreamBuilder<MediaItem?>(
      stream: audio.mediaItem,
      initialData: audio.mediaItem.valueOrNull,
      builder: (context, snap) {
        final m = snap.data;
        if (m == null) return const SizedBox.shrink();
        final flow = isFlowSurfacePreset();
        final isDark = Theme.of(context).brightness == Brightness.dark;
        final dockBg = flow
            ? (isDark ? const Color(0xFF000000) : const Color(0xFFF4F3EE))
            : _kPlayerDockBg;
        final dockInk = flow
            ? (isDark ? const Color(0xFFF6F6F8) : const Color(0xFF101012))
            : Colors.white;
        final dockMuted = dockInk.withValues(alpha: flow ? (isDark ? 0.56 : 0.58) : 0.54);
        final dockHairline = dockInk.withValues(alpha: isDark ? 0.13 : 0.11);
        final innerCard = Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: flow ? BorderRadius.circular(16) : BorderRadius.zero,
            onTap: () => openPlayer(context),
            // Long press: the same actions as ⋮ on a track (download, playlist, delete…).
            onLongPress: audio.current == null ? null : () => showTrackMenu(context, audio.current!),
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                flow ? 12 : hPad,
                flow ? (ultra ? 9 : 11) : (ultra ? 5 : 7),
                flow ? 12 : hPad,
                flow ? (ultra ? 9 : 10) : ((ultra ? 7 : 10) + bottomInset),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!flow)
                    // Signature centered pull-up grabber directly beneath curved app card
                    Container(
                      width: 30,
                      height: 3.5,
                      margin: EdgeInsets.only(bottom: ultra ? 6 : 8),
                      decoration: BoxDecoration(
                        color: dockInk.withValues(alpha: 0.24),
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 220),
                        switchInCurve: Curves.easeOutCubic,
                        switchOutCurve: Curves.easeInCubic,
                        child: KeyedSubtree(
                          key: ValueKey('a${m.id}'),
                          child: _Art(
                            m.artUri?.toString(),
                            flow ? (ultra ? 38.0 : 40.0) : artDim,
                            flow ? 7 : (ultra ? 9 : 11),
                          ),
                        ),
                      ),
                      SizedBox(width: ultra ? 9 : 12),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                Expanded(
                                  child: AnimatedSwitcher(
                                    duration: const Duration(milliseconds: 220),
                                    layoutBuilder: (cur, prev) => Stack(
                                      alignment: Alignment.centerLeft,
                                      children: [...prev, ?cur],
                                    ),
                                    child: Column(
                                      key: ValueKey('t${m.id}'),
                                      mainAxisSize: MainAxisSize.min,
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Marquee(
                                          m.title,
                                          style: TextStyle(
                                            fontWeight: FontWeight.w700,
                                            fontSize: ultra ? 13.5 : 14.5,
                                            color: dockInk.withValues(alpha: 0.96),
                                          ),
                                        ),
                                        if ((m.artist ?? '').isNotEmpty)
                                          Text(
                                            m.artist ?? '',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              color: dockMuted,
                                              fontSize: ultra ? 11.5 : 12.2,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                                SizedBox(width: ultra ? 6 : 10),
                                IconButton(
                                  style: IconButton.styleFrom(
                                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                    minimumSize: Size.square(nextDim),
                                    fixedSize: Size.square(nextDim),
                                    padding: EdgeInsets.zero,
                                    backgroundColor: flow
                                        ? Colors.transparent
                                        : Colors.white.withValues(alpha: 0.11),
                                    foregroundColor: dockInk.withValues(alpha: 0.90),
                                    side: flow ? BorderSide(color: dockHairline) : null,
                                    shape: const CircleBorder(),
                                  ),
                                  iconSize: ultra ? 18 : 20,
                                  onPressed: audio.skipToNext,
                                  icon: flow
                                      ? PolyMinimalIcon(
                                          PolyIconKind.next,
                                          size: ultra ? 15 : 16,
                                          color: dockInk,
                                        )
                                      : const Icon(Icons.skip_next_rounded),
                                ),
                                SizedBox(width: ultra ? 6 : 8),
                                _PlayPause(size: playDim, lightCircle: !flow, circleAlways: true),
                              ],
                            ),
                            if (!flow) ...[
                              SizedBox(height: ultra ? 3 : 5),
                              const _MiniProgress(),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );

        return ClampedTextScale.chrome(
          child: ColoredBox(
            color: dockBg,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragUpdate: (d) {
                setState(() => _dragX = (_dragX + d.delta.dx).clamp(-120.0, 120.0));
              },
              onHorizontalDragCancel: () => setState(() => _dragX = 0),
              onHorizontalDragEnd: (d) {
                final v = d.primaryVelocity ?? 0;
                if (v <= -250 || _dragX <= -56) {
                  HapticFeedback.selectionClick();
                  audio.skipToNext();
                } else if (v >= 250 || _dragX >= 56) {
                  HapticFeedback.selectionClick();
                  audio.skipToPrevious();
                }
                setState(() => _dragX = 0);
              },
              onVerticalDragUpdate: (d) {
                if (d.delta.dy < 0 || _dragUpY < 0) {
                  _dragUpY = (_dragUpY + d.delta.dy).clamp(-90.0, 0.0);
                }
              },
              onVerticalDragCancel: () => _dragUpY = 0,
              onVerticalDragEnd: (d) {
                final v = d.primaryVelocity ?? 0;
                final shouldOpen = v <= -180 || _dragUpY <= -28;
                _dragUpY = 0;
                if (shouldOpen) {
                  HapticFeedback.selectionClick();
                  openPlayer(context);
                }
              },
              child: TweenAnimationBuilder<double>(
                tween: Tween<double>(begin: 0, end: _dragX * 0.25),
                duration: Duration(milliseconds: _dragX == 0 ? 220 : 0),
                curve: Curves.easeOutCubic,
                builder: (context, dx, child) => Transform.translate(
                  offset: Offset(dx, 0),
                  child: child,
                ),
                child: flow
                    ? Padding(
                        padding: EdgeInsets.fromLTRB(14, 6, 14, 2 + bottomInset),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: dockBg,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: dockHairline, width: 1),
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(15),
                            child: Stack(
                              children: [
                                innerCard,
                                const Positioned(
                                  top: 0,
                                  left: 0,
                                  right: 0,
                                  child: _FlowMiniTopEdgeProgress(),
                                ),
                              ],
                            ),
                          ),
                        ),
                      )
                    : innerCard,
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Variant C (Top Edge Hairline): razor-thin 2.2px glowing progress strip along
/// the top rim of the Flow Surface MiniPlayer card — matching Desktop 1:1 with
/// whisper-subtle 6% unfilled track so 0% paused never looks like a grey rod.
class _FlowMiniTopEdgeProgress extends StatelessWidget {
  const _FlowMiniTopEdgeProgress();

  @override
  Widget build(BuildContext context) {
    final isLight = Theme.of(context).brightness == Brightness.light;
    return IgnorePointer(
      child: StreamBuilder<Duration>(
        stream: audio.player.positionStream,
        initialData: audio.player.position,
        builder: (context, snap) {
          final total =
              audio.player.duration ?? audio.mediaItem.valueOrNull?.duration ?? Duration.zero;
          final pos = snap.data ?? Duration.zero;
          final frac = total.inMilliseconds > 0
              ? (pos.inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0)
              : 0.0;
          return SizedBox(
            height: 8,
            width: double.infinity,
            child: CustomPaint(
              painter: _FlowTopEdgeProgressPainter(
                frac: frac,
                isLight: isLight,
              ),
            ),
          );
        },
      ),
    );
  }
}

class _FlowTopEdgeProgressPainter extends CustomPainter {
  const _FlowTopEdgeProgressPainter({
    required this.frac,
    required this.isLight,
  });

  final double frac;
  final bool isLight;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 1) return;
    final p = frac.clamp(0.0, 1.0);
    const barH = 2.2;
    final railColor = (isLight ? const Color(0xFF101012) : Colors.white)
        .withValues(alpha: 0.06);

    // 1. Whisper-subtle 6% unfilled top rim
    canvas.drawRect(
      Rect.fromLTWH(0, 0, size.width, barH),
      Paint()..color = railColor,
    );

    // 2. Played glowing top hairline
    final fillW = size.width * p;
    if (p <= 0.0008 || fillW < 0.8) return;

    final barRect = RRect.fromRectAndCorners(
      Rect.fromLTWH(0, 0, fillW, barH),
      topRight: const Radius.circular(999),
      bottomRight: const Radius.circular(999),
    );

    if (isLight) {
      canvas.drawRRect(
        barRect,
        Paint()..color = const Color(0xFF101012),
      );
      canvas.drawCircle(
        Offset(fillW.clamp(2.0, size.width - 2.0), barH * 0.5),
        2.0,
        Paint()..color = const Color(0xFF101012),
      );
    } else {
      final shader = ui.Gradient.linear(
        Offset.zero,
        Offset(size.width, 0),
        kFlowSpectralColors,
        const [0.0, 0.22, 0.45, 0.66, 0.84, 1.0],
      );
      // Soft spectral downward glow
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(0, 0, fillW, barH + 2.4),
          const Radius.circular(999),
        ),
        Paint()
          ..shader = shader
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4.5)
          ..color = Colors.white.withValues(alpha: 0.46),
      );
      canvas.drawRRect(barRect, Paint()..shader = shader);

      // Tiny luminous white head spark
      final headX = fillW.clamp(3.0, size.width - 3.0);
      final headRect = RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset(headX, barH * 0.55), width: 6.0, height: 3.4),
        const Radius.circular(999),
      );
      canvas.drawRRect(
        headRect,
        Paint()
          ..color = Colors.white.withValues(alpha: 0.60)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3.2),
      );
      canvas.drawRRect(headRect, Paint()..color = Colors.white);
    }
  }

  @override
  bool shouldRepaint(covariant _FlowTopEdgeProgressPainter oldDelegate) =>
      (oldDelegate.frac - frac).abs() > 0.0004 || oldDelegate.isLight != isLight;
}

/// Sleek horizontal progress line with a crisp vertical playhead tick inside
/// the MiniPlayer dock. Tap or drag anywhere on it to seek.
class _MiniProgress extends StatefulWidget {
  const _MiniProgress();
  @override
  State<_MiniProgress> createState() => _MiniProgressState();
}

class _MiniProgressState extends State<_MiniProgress> {
  double? _drag; // 0..1 while the finger is on the line

  Duration get _total {
    final pDur = audio.player.duration;
    if (pDur != null && pDur > Duration.zero) return pDur;
    final mDur = audio.mediaItem.valueOrNull?.duration;
    if (mDur != null && mDur > Duration.zero) return mDur;
    final cur = audio.current;
    if (cur != null && cur.durationSec > 0) {
      return Duration(milliseconds: (cur.durationSec * 1000).round());
    }
    return Duration.zero;
  }

  void _at(Offset local, double width) {
    if (_total == Duration.zero || width <= 0) return;
    setState(() => _drag = (local.dx / width).clamp(0.0, 1.0));
  }

  void _release() {
    final d = _drag;
    if (d == null) return;
    HapticFeedback.selectionClick();
    audio.seek(_total * d);
    setState(() => _drag = null);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final w = c.maxWidth;
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (d) => _at(d.localPosition, w),
        onTapUp: (_) => _release(),
        onTapCancel: () => setState(() => _drag = null),
        onHorizontalDragStart: (d) => _at(d.localPosition, w),
        onHorizontalDragUpdate: (d) => _at(d.localPosition, w),
        onHorizontalDragEnd: (_) => _release(),
        onHorizontalDragCancel: () => setState(() => _drag = null),
        child: SizedBox(
          height: 14,
          child: StreamBuilder<Duration>(
            stream: audio.player.positionStream,
            initialData: audio.player.position,
            builder: (context, snap) {
              final total = _total;
              final pos = snap.data ?? Duration.zero;
              final v = _drag ?? (total.inMilliseconds > 0 ? (pos.inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0) : 0.0);
              if (isFlowSurfacePreset()) {
                final isLight = Theme.of(context).brightness == Brightness.light;
                return Stack(
                  clipBehavior: Clip.none,
                  alignment: Alignment.centerLeft,
                  children: [
                    SizedBox(
                      width: w,
                      height: 14,
                      child: CustomPaint(
                        painter: _FlowGlowingStripPainter(
                          frac: v,
                          isLight: isLight,
                          scrubbing: _drag != null,
                        ),
                      ),
                    ),
                    if (_drag != null)
                      Positioned(
                        bottom: 14,
                        left: (w * v - 24).clamp(0.0, (w - 48).clamp(0.0, double.infinity)),
                        width: 48,
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 1.5),
                          decoration: BoxDecoration(
                            color: isLight ? const Color(0xFF101012) : const Color(0xFFF6F6F8),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            _fmt(total * v),
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: isLight ? const Color(0xFFF4F3EE) : const Color(0xFF050506),
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              }
              final trackH = _drag == null ? 2.0 : 3.5;
              final tickH = _drag == null ? 9.0 : 12.0;
              final tickW = _drag == null ? 2.2 : 3.0;
              final tickLeft = (w * v - tickW / 2)
                  .clamp(0.0, math.max(0.0, w - tickW))
                  .toDouble();
              return Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.centerLeft,
                children: [
                  // Remaining track
                  Container(
                    height: trackH,
                    width: w,
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                  // Active elapsed track
                  Container(
                    height: trackH,
                    width: (w * v).clamp(0.0, w),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.90),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                  // Crisp vertical playhead tick `|`
                  Positioned(
                    left: tickLeft,
                    child: Container(
                      width: tickW,
                      height: tickH,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.96),
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  ),
                  if (_drag != null)
                    Positioned(
                      bottom: 14,
                      left: (w * v - 24).clamp(0.0, (w - 48).clamp(0.0, double.infinity)),
                      width: 48,
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 1.5),
                        decoration: BoxDecoration(
                          color: const Color(0xFFE8EAEE),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          _fmt(total * v),
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Color(0xFF0B0C0F),
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      );
    });
  }

  static String _fmt(Duration d) => '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';
}

class _PlayPause extends StatefulWidget {
  const _PlayPause({
    required this.size,
    this.lightCircle = false,
    this.circleAlways = false,
  });
  final double size;
  final bool lightCircle;
  final bool circleAlways;
  @override
  State<_PlayPause> createState() => _PlayPauseState();
}

class _PlayPauseState extends State<_PlayPause> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    final lava = isLavaGlassPreset();
    final flow = isFlowSurfacePreset();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bgColor = flow
        ? (isDark ? const Color(0xFFF6F6F8) : const Color(0xFF101012))
        : (widget.lightCircle
            ? const Color(0xFFE6E8ED)
            : (lava ? LavaGlassPalette.satinWhite : s.primary));
    final fgColor = flow
        ? (isDark ? const Color(0xFF050506) : const Color(0xFFF4F3EE))
        : (widget.lightCircle
            ? const Color(0xFF0B0C0F)
            : (lava ? LavaGlassPalette.satinInk : s.onPrimary));
    final sz = widget.size;
    return StreamBuilder<PlaybackState>(
      stream: audio.playbackState,
      initialData: audio.playbackState.valueOrNull,
      builder: (context, snap) {
        final st = snap.data;
        final playing = st?.playing ?? false;
        final loading = st?.processingState == AudioProcessingState.loading || st?.processingState == AudioProcessingState.buffering;
        final radius = (widget.lightCircle || widget.circleAlways)
            ? sz / 2
            : (playing ? sz * 0.30 : sz / 2);
        return GestureDetector(
          onTapDown: (_) => setState(() => _pressed = true),
          onTapUp: (_) => setState(() => _pressed = false),
          onTapCancel: () => setState(() => _pressed = false),
          child: AnimatedScale(
            scale: _pressed ? 0.92 : 1.0,
            duration: const Duration(milliseconds: 130),
            curve: Curves.easeOutCubic,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 240),
              curve: Curves.easeOutCubic,
              width: sz,
              height: sz,
              decoration: BoxDecoration(
                color: bgColor,
                borderRadius: BorderRadius.circular(radius),
                boxShadow: sz >= 70 && !flow
                    ? [
                        BoxShadow(
                          color: lava
                              ? Colors.black.withValues(alpha: 0.48)
                              : s.primary.withValues(alpha: playing ? .30 : .14),
                          blurRadius: playing ? 20 : 10,
                          offset: const Offset(0, 6),
                        ),
                      ]
                    : null,
              ),
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  borderRadius: BorderRadius.circular(radius),
                  onTap: () {
                    tick();
                    playing ? audio.pause() : audio.play();
                  },
                  child: Center(
                    child: loading && !playing
                        ? SizedBox.square(
                            dimension: sz * .4,
                            child: PolyLiquidLoader(strokeWidth: 2.5, color: fgColor),
                          )
                        : AnimatedSwitcher(
                            duration: const Duration(milliseconds: 180),
                            switchInCurve: Curves.easeOutCubic,
                            switchOutCurve: Curves.easeInCubic,
                            transitionBuilder: (c, a) => FadeTransition(
                              opacity: a,
                              child: ScaleTransition(scale: Tween<double>(begin: 0.85, end: 1.0).animate(a), child: c),
                            ),
                            child: Icon(
                              playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                              key: ValueKey(playing),
                              color: fgColor,
                              size: sz * .5,
                            ),
                          ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _PlayerTopPeekCard extends StatefulWidget {
  const _PlayerTopPeekCard({
    required this.curtainHeight,
    required this.frostAmount,
    required this.openAmount,
    required this.dragAmount,
    required this.onTapDismiss,
  });

  final double curtainHeight;
  final double frostAmount;
  final double openAmount;
  final double dragAmount;
  final VoidCallback onTapDismiss;

  @override
  State<_PlayerTopPeekCard> createState() => _PlayerTopPeekCardState();
}

class _PlayerTopPeekCardState extends State<_PlayerTopPeekCard> {
  double _curtainDragY = 0.0;

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final topPad = mq.padding.top;
    final frost = widget.frostAmount.clamp(0.0, 1.0);
    final hintOpacity = ((frost - 0.30) / 0.70).clamp(0.0, 1.0);
    final isLight = Theme.of(context).brightness == Brightness.light;
    final pillBlur = (14.0 * hintOpacity).clamp(0.0, 14.0);

    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      height: widget.curtainHeight,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: widget.onTapDismiss,
        onVerticalDragUpdate: (d) {
          if (d.delta.dy > 0) _curtainDragY += d.delta.dy;
        },
        onVerticalDragCancel: () => _curtainDragY = 0,
        onVerticalDragEnd: (d) {
          final v = d.primaryVelocity ?? 0;
          final dismiss = v > 220 || _curtainDragY > 36;
          _curtainDragY = 0;
          if (dismiss) widget.onTapDismiss();
        },
        child: Material(
          type: MaterialType.transparency,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // Ultra-subtle top gradient scrim so the status bar stays crisp
              // while blending seamlessly into the dark/light player backdrop.
              if (frost > 0.005)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  height: topPad + _kCurtainExtraHeight + 8,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          stops: const [0.0, 0.56, 1.0],
                          colors: isLight
                              ? [
                                  const Color(0xFFF2F2F5)
                                      .withValues(alpha: 0.72 * frost),
                                  const Color(0xFFF2F2F5)
                                      .withValues(alpha: 0.24 * frost),
                                  Colors.transparent,
                                ]
                              : [
                                  const Color(0xFF06070A)
                                      .withValues(alpha: 0.62 * frost),
                                  const Color(0xFF06070A)
                                      .withValues(alpha: 0.22 * frost),
                                  Colors.transparent,
                                ],
                        ),
                      ),
                    ),
                  ),
                ),
              // Compact dark smoked frosted pill sitting gracefully below the
              // status bar instead of a full-width opaque grey slab.
              if (hintOpacity > 0.01)
                Align(
                  alignment: Alignment.topCenter,
                  child: Padding(
                    padding: EdgeInsets.only(top: topPad + 6),
                    child: Opacity(
                      opacity: hintOpacity,
                      child: Transform.translate(
                        offset: Offset(0, -8.0 * (1.0 - hintOpacity)),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(
                                  alpha: isLight ? 0.08 : 0.26,
                                ),
                                blurRadius: 12,
                                offset: const Offset(0, 3),
                              ),
                            ],
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(999),
                            child: BackdropFilter(
                              filter: ImageFilter.blur(
                                sigmaX: pillBlur,
                                sigmaY: pillBlur,
                              ),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 13,
                                  vertical: 6,
                                ),
                                decoration: BoxDecoration(
                                  color: isLight
                                      ? const Color(0xCCF7F7FA)
                                      : const Color(0xB80E1015),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: isLight
                                        ? Colors.black.withValues(alpha: 0.09)
                                        : Colors.white.withValues(alpha: 0.10),
                                    width: 0.85,
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.keyboard_arrow_down_rounded,
                                      size: 16,
                                      color: isLight
                                          ? Colors.black.withValues(alpha: 0.66)
                                          : Colors.white.withValues(alpha: 0.78),
                                    ),
                                    const SizedBox(width: 5),
                                    Text(
                                      tr('Deslize para baixo para ocultar'),
                                      style: TextStyle(
                                        fontFamily: 'Onest',
                                        fontFamilyFallback: polyFontFallback,
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w500,
                                        letterSpacing: 0.1,
                                        height: 1.15,
                                        decoration: TextDecoration.none,
                                        decorationColor: Colors.transparent,
                                        color: isLight
                                            ? Colors.black
                                                .withValues(alpha: 0.68)
                                            : Colors.white
                                                .withValues(alpha: 0.78),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PlayerAdaptiveBackdrop extends StatelessWidget {
  const _PlayerAdaptiveBackdrop({
    required this.artUrl,
    required this.coverGlow,
    required this.gradient,
    required this.surface,
  });

  final String? artUrl;
  final Color? coverGlow;
  final AppGradient gradient;
  final Color surface;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    final hasTrackArt = _canLoadBackdropArtUrl(artUrl);
    final inTest = WidgetsBinding.instance.runtimeType.toString().contains('Test');
    if (!hasTrackArt) {
      return Stack(
        key: const ValueKey('player_adaptive_backdrop_fallback'),
        fit: StackFit.expand,
        children: [
          GradientBackdrop(override: gradient, child: const SizedBox.expand()),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.transparent,
                  surface.withValues(alpha: .36),
                  surface,
                ],
                stops: const [0.0, 0.56, 0.96],
              ),
            ),
          ),
        ],
      );
    }

    final targetGlow = coverGlow ?? gradient.color ?? gradient.accent ?? s.primary;
    return RepaintBoundary(
      child: Stack(
        key: const ValueKey('player_adaptive_backdrop'),
        fit: StackFit.expand,
        children: [
          if (!inTest)
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 300),
              child: SizedBox.expand(
                key: ValueKey('pbg:$artUrl'),
                child: SoftBlurredCover(
                  url: artUrl!,
                  blurSigma: 18,
                  opacity: 0.52,
                ),
              ),
            ),
        TweenAnimationBuilder<Color?>(
          tween: ColorTween(begin: targetGlow, end: targetGlow),
          duration: const Duration(milliseconds: 420),
          curve: Curves.easeOutCubic,
          builder: (context, color, _) {
            final glow = color ?? targetGlow;
            return Stack(
              fit: StackFit.expand,
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: RadialGradient(
                      center: const Alignment(0.0, -0.42),
                      radius: 1.32,
                      colors: [
                        glow.withValues(alpha: .46),
                        glow.withValues(alpha: .16),
                        glow.withValues(alpha: 0.0),
                      ],
                      stops: const [0.0, 0.50, 1.0],
                    ),
                  ),
                ),
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: RadialGradient(
                      center: const Alignment(0.76, -0.58),
                      radius: 1.12,
                      colors: [
                        glow.withValues(alpha: .22),
                        glow.withValues(alpha: 0.0),
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                surface.withValues(alpha: .10),
                surface.withValues(alpha: .46),
                surface,
              ],
              stops: const [0.0, 0.50, 0.94],
            ),
          ),
        ),
      ],
      ),
    );
  }
}

class PlayerPage extends StatefulWidget {
  const PlayerPage({
    super.key,
    this.dragProgress,
    this.dragOffset,
    this.initialTab = 0,
  });
  final ValueNotifier<double>? dragProgress;
  final ValueNotifier<double>? dragOffset;
  final int initialTab;

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> with SingleTickerProviderStateMixin {
  final _scrollCtrl = ScrollController();
  final GlobalKey _tabsSectionKey = GlobalKey();
  late final ValueNotifier<int> _tabIndex =
      ValueNotifier<int>(widget.initialTab.clamp(0, 2));
  final ValueNotifier<WidgetBuilder?> _lyricsCornerSlot = ValueNotifier(null);
  late final AnimationController _snapCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 240),
  );

  StreamSubscription<MediaItem?>? _mediaSub;
  String? _artKey;
  Color? _coverGlow;
  String? _artistAvatarKey;
  String? _artistAvatarUrl;

  double _dragY = 0.0;
  double _snapFrom = 0.0;
  double _lastVelocityY = 0.0;
  DateTime? _lastMoveTime;
  bool _dismissing = false;
  double _coverDragX = 0.0;

  @override
  void initState() {
    super.initState();
    _snapCtrl.addListener(() {
      if (!mounted) return;
      final next = _snapFrom * (1.0 - Curves.easeOutCubic.transform(_snapCtrl.value));
      setState(() => _dragY = next);
      widget.dragOffset?.value = next;
      widget.dragProgress?.value = (next / 320.0).clamp(0.0, 1.0);
    });
    appGradient.addListener(_onGradientChanged);
    _syncCoverGlow();
    _syncArtistAvatar();
    _mediaSub = audio.mediaItem.listen((_) {
      if (mounted) {
        _syncCoverGlow();
        _syncArtistAvatar();
      }
    });
  }

  @override
  void dispose() {
    appGradient.removeListener(_onGradientChanged);
    _mediaSub?.cancel();
    _snapCtrl.dispose();
    _scrollCtrl.dispose();
    _tabIndex.dispose();
    _lyricsCornerSlot.dispose();
    super.dispose();
  }

  void _syncArtistAvatar() {
    final name = (audio.mediaItem.valueOrNull?.artist ?? audio.current?.artist ?? '').trim();
    if (name == _artistAvatarKey) return;
    _artistAvatarKey = name;
    if (name.isEmpty) {
      if (_artistAvatarUrl != null && mounted) setState(() => _artistAvatarUrl = null);
      return;
    }
    final inTest = WidgetsBinding.instance.runtimeType.toString().contains('Test');
    if (inTest) return;
    lookupArtistAvatar(name).then((u) {
      if (!mounted || _artistAvatarKey != name) return;
      if (u != _artistAvatarUrl) setState(() => _artistAvatarUrl = u);
    }).catchError((_) {});
  }

  void _scrollToTabs() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _tabsSectionKey.currentContext;
      if (ctx != null && mounted) {
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.08,
          duration: const Duration(milliseconds: 340),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  void _onGradientChanged() {
    if (!mounted) return;
    if (appGradient.value.on) {
      _syncCoverGlow(force: true);
    }
    setState(() {});
  }

  void _syncCoverGlow({bool force = false}) {
    final url = audio.mediaItem.valueOrNull?.artUri?.toString() ?? audio.current?.artwork;
    if (!force && url == _artKey) return;
    _artKey = url;
    if (!appGradient.value.on || !_canLoadBackdropArtUrl(url)) {
      if (_coverGlow != null) setState(() => _coverGlow = null);
      return;
    }
    final cached = peekAmbientCoverGlow(url);
    if (cached != null) {
      if (_coverGlow != cached) setState(() => _coverGlow = cached);
      return;
    }
    if (_coverGlow != null) setState(() => _coverGlow = null);
    resolveAmbientCoverGlow(url!).then((vivid) {
      if (vivid != null && mounted && _artKey == url) {
        setState(() => _coverGlow = vivid);
      }
    });
  }

  void _updateDragY(double next) {
    final clamped = next.clamp(0.0, 900.0);
    if ((clamped - _dragY).abs() < 0.05) return;
    setState(() => _dragY = clamped);
    widget.dragOffset?.value = clamped;
    widget.dragProgress?.value = (clamped / 320.0).clamp(0.0, 1.0);
  }

  void _recordPointerMove(PointerMoveEvent e) {
    final now = DateTime.now();
    if (_lastMoveTime != null) {
      final dtMs = now.difference(_lastMoveTime!).inMicroseconds / 1000.0;
      if (dtMs > 1.0 && dtMs < 100.0) {
        _lastVelocityY = (e.delta.dy / dtMs) * 1000.0;
      }
    }
    _lastMoveTime = now;
  }

  void _finishSheetDrag(double velocity) {
    if (_dismissing || _dragY <= 0) return;
    if (_dragY > 125 || velocity > 650) {
      _dismissing = true;
      HapticFeedback.lightImpact();
      _dismissKeyboardAndFocus();
      Navigator.of(context).maybePop();
      return;
    }
    _snapFrom = _dragY;
    _snapCtrl.forward(from: 0.0);
  }

  bool _onScrollNotification(ScrollNotification n) {
    if (n.depth != 0 || n.metrics.axis != Axis.vertical || _dismissing) return false;
    if (n is OverscrollNotification && n.overscroll < 0 && n.dragDetails != null) {
      _snapCtrl.stop();
      final damping = 1.0 / (1.0 + _dragY / 520.0);
      _updateDragY(_dragY + (-n.overscroll) * 0.92 * damping);
    } else if (n is ScrollUpdateNotification && _dragY > 0 && n.dragDetails != null) {
      final delta = n.scrollDelta ?? 0.0;
      if (delta > 0) {
        _snapCtrl.stop();
        _updateDragY(_dragY - delta);
        if (_scrollCtrl.hasClients && _scrollCtrl.offset > 0) {
          _scrollCtrl.jumpTo(0);
        }
      }
    } else if (n is ScrollEndNotification && _dragY > 0) {
      final v = n.dragDetails?.primaryVelocity ?? _lastVelocityY;
      _finishSheetDrag(v);
      _lastVelocityY = 0.0;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final s = t.colorScheme;
    final layout = ScreenLayout.of(context);
    final screenH = math.max(1.0, MediaQuery.sizeOf(context).height);
    final solidSurface = s.surface.withValues(alpha: 1.0);
    final pulled = _dragY > 0.5;
    final isRecedingSheet =
        widget.dragOffset != null && !layout.isLandscape && screenH >= 640;
    final sheetScale = (!isRecedingSheet && pulled)
        ? (1.0 - (_dragY / screenH) * 0.12).clamp(0.93, 1.0)
        : 1.0;

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Listener(
        onPointerMove: _recordPointerMove,
        onPointerUp: (_) {
          if (_dragY > 0 && !_snapCtrl.isAnimating) {
            _finishSheetDrag(_lastVelocityY);
            _lastVelocityY = 0.0;
          }
        },
        onPointerCancel: (_) {
          if (_dragY > 0 && !_snapCtrl.isAnimating) {
            _finishSheetDrag(0);
            _lastVelocityY = 0.0;
          }
        },
        child: Transform.translate(
          offset: Offset(0, isRecedingSheet ? 0.0 : _dragY),
          child: Transform.scale(
            scale: sheetScale,
            alignment: Alignment.topCenter,
            child: ValueListenableBuilder<AppGradient>(
                valueListenable: appGradient,
                builder: (context, grad, _) => StreamBuilder<MediaItem?>(
                  stream: audio.mediaItem,
                  initialData: audio.mediaItem.valueOrNull,
                  builder: (context, snap) {
                    final m = snap.data;
                    final activeArtUrl = m?.artUri?.toString() ?? audio.current?.artwork;
                    final flow = isFlowSurfacePreset();
                    final isDarkTheme = Theme.of(context).brightness == Brightness.dark;
                    final flowBg = isDarkTheme
                        ? const Color(0xFF000000)
                        : const Color(0xFFF4F3EE);
                    return ColoredBox(
                      key: const ValueKey('player_sheet_bg'),
                      color: flow
                          ? flowBg
                          : (isLavaGlassPreset()
                              ? LavaGlassPalette.obsidianVoid
                              : solidSurface),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (flow && !grad.on)
                            Positioned(
                              top: 0,
                              left: 0,
                              right: 0,
                              height: 240,
                              child: IgnorePointer(
                                child: FlowSurfaceCanvas(
                                  mode: FlowSurfaceMode.halftoneWave,
                                  isLight: !isDarkTheme,
                                  plasmaTarget: const FlowPlasmaTarget(
                                    centerX: 0.86,
                                    centerY: 0.34,
                                    spread: 0.72,
                                    intensity: 0.64,
                                    paletteMix: 0.25,
                                    safeLeftPx: 204.0,
                                    minSafeLeft: 0.50,
                                    maxSafeLeft: 0.68,
                                  ),
                                ),
                              ),
                            )
                          else if (isLavaGlassPreset())
                            const Positioned.fill(
                              child: LavaWaveShaderView(
                                mode: LavaWaveMode.mobilePlayerHalo,
                                grain: 0.048,
                              ),
                            )
                          else if (grad.on)
                            Positioned.fill(
                              child: IgnorePointer(
                                child: _PlayerAdaptiveBackdrop(
                                  artUrl: activeArtUrl,
                                  coverGlow: _coverGlow,
                                  gradient: grad,
                                  surface: flow ? flowBg : solidSurface,
                                ),
                              ),
                            ),
                          Padding(
                            padding: EdgeInsets.only(
                              top: isRecedingSheet
                                  ? (MediaQuery.paddingOf(context).top +
                                      _kCurtainExtraHeight)
                                  : 0.0,
                            ),
                            child: SafeArea(
                              top: !isRecedingSheet,
                              child: LayoutBuilder(
                        builder: (context, box) {
                          final w = box.maxWidth;
                          final h = box.maxHeight;
                          final twoPane = w >= 520 && (w > h * 1.15 || h < 560);
                          final shortH = h < 660;
                          final hPad = layout.playerHorizontalPadding;
                          final topBtnDim = layout.iconTapSize;
                          final topBtnStyle = layout.compactIconButtonStyle(size: topBtnDim);
                          final actionBtnDim = layout.iconTapSize;

                          final topBar = GestureDetector(
                            behavior: HitTestBehavior.translucent,
                            onVerticalDragStart: (_) => _snapCtrl.stop(),
                            onVerticalDragUpdate: (d) {
                              final damping = d.delta.dy > 0 ? 1.0 / (1.0 + _dragY / 520.0) : 1.0;
                              _updateDragY(_dragY + d.delta.dy * damping);
                            },
                            onVerticalDragEnd: (d) => _finishSheetDrag(d.primaryVelocity ?? _lastVelocityY),
                            onVerticalDragCancel: () => _finishSheetDrag(0),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (!twoPane) ...[
                                  const SizedBox(height: 4),
                                  Center(
                                    child: Container(
                                      width: 36,
                                      height: 4,
                                      decoration: BoxDecoration(
                                        color: s.onSurfaceVariant.withValues(alpha: .38),
                                        borderRadius: BorderRadius.circular(999),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                ],
                                ClampedTextScale.chrome(
                                  child: Row(children: [
                                    if (twoPane || !isRecedingSheet) ...[
                                      IconButton(
                                        style: topBtnStyle,
                                        tooltip: tr('Recolher'),
                                        onPressed: () {
                                          _dismissKeyboardAndFocus();
                                          Navigator.maybePop(context);
                                        },
                                        icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 28),
                                      ),
                                      const SizedBox(width: 6),
                                    ],
                                    Expanded(
                                      child: Align(
                                        alignment: Alignment.centerRight,
                                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                                          ValueListenableBuilder<Map<String, dynamic>?>(
                                            valueListenable: Together.instance.room,
                                            builder: (context, room, _) => room == null
                                                ? IconButton(
                                                    style: topBtnStyle,
                                                    tooltip: tr('Ouvir junto'),
                                                    onPressed: () => showTogetherSheet(context),
                                                    icon: const Icon(Icons.groups_rounded),
                                                  )
                                                : ValueListenableBuilder<int>(
                                                    valueListenable: Together.instance.unreadChat,
                                                    builder: (context, unread, _) {
                                                      final membersCount = (room['members'] as List? ?? const []).length;
                                                      return IconButton.filledTonal(
                                                        style: topBtnStyle,
                                                        tooltip: tr('Ouvir junto'),
                                                        onPressed: () => showTogetherSheet(context),
                                                        icon: Badge(
                                                          backgroundColor: unread > 0 ? s.primary : null,
                                                          textColor: unread > 0 ? s.onPrimary : null,
                                                          label: Text(unread > 0 ? (unread > 99 ? '99+' : '$unread') : '$membersCount'),
                                                          child: const Icon(Icons.groups_rounded),
                                                        ),
                                                      );
                                                    },
                                                  ),
                                          ),
                                          if (audio.isWave)
                                            const Flexible(
                                              child: Padding(
                                                padding: EdgeInsets.symmetric(horizontal: 4),
                                                child: WaveStreakBadge(compact: true),
                                              ),
                                            ),
                                        ]),
                                      ),
                                    ),
                                  ]),
                                ),
                              ],
                            ),
                          );

                          Widget buildCover(double maxSide) {
                            final radius = (maxSide * 0.115).clamp(18.0, 40.0);
                            final artRawUrl = m?.artUri?.toString() ?? audio.current?.artwork;
                            return GestureDetector(
                              // Hold the cover: double speed while the finger stays down.
                              onLongPressStart: (_) {
                                tick();
                                audio.holdFast(true);
                              },
                              onLongPressEnd: (_) => audio.holdFast(false),
                              onLongPressCancel: () => audio.holdFast(false),
                              onVerticalDragStart: (_) => _snapCtrl.stop(),
                              onVerticalDragUpdate: (d) {
                                final damping = d.delta.dy > 0 ? 1.0 / (1.0 + _dragY / 520.0) : 1.0;
                                _updateDragY(_dragY + d.delta.dy * damping);
                              },
                              onVerticalDragEnd: (d) {
                                final v = d.primaryVelocity ?? _lastVelocityY;
                                if (_dragY <= 0 && v > 320) {
                                  Navigator.maybePop(context);
                                  return;
                                }
                                _finishSheetDrag(v);
                              },
                              onVerticalDragCancel: () => _finishSheetDrag(0),
                              onHorizontalDragUpdate: (d) {
                                setState(() => _coverDragX = (_coverDragX + d.delta.dx).clamp(-160.0, 160.0));
                              },
                              onHorizontalDragCancel: () => setState(() => _coverDragX = 0),
                              onHorizontalDragEnd: (d) {
                                final v = d.primaryVelocity ?? 0;
                                if (v < -280 || _coverDragX < -72) {
                                  tick();
                                  audio.skipToNext();
                                } else if (v > 280 || _coverDragX > 72) {
                                  tick();
                                  audio.skipToPrevious();
                                }
                                setState(() => _coverDragX = 0);
                              },
                              child: Center(
                                child: ConstrainedBox(
                                  constraints: BoxConstraints(maxWidth: maxSide, maxHeight: maxSide),
                                  child: AspectRatio(
                                    aspectRatio: 1,
                                    child: StreamBuilder<PlaybackState>(
                                      stream: audio.playbackState,
                                      initialData: audio.playbackState.valueOrNull,
                                      builder: (context, pSnap) {
                                        final playing = pSnap.data?.playing ?? false;
                                        return TweenAnimationBuilder<double>(
                                          tween: Tween<double>(begin: 0, end: _coverDragX),
                                          duration: Duration(milliseconds: _coverDragX == 0 ? 220 : 0),
                                          curve: Curves.easeOutCubic,
                                          builder: (context, dx, child) => Transform.translate(
                                            offset: Offset(dx * 0.30, 0),
                                            child: child,
                                          ),
                                          child: AnimatedScale(
                                            scale: playing ? 1.0 : 0.95,
                                            duration: const Duration(milliseconds: 320),
                                            curve: Curves.easeOutCubic,
                                            child: AnimatedContainer(
                                              duration: const Duration(milliseconds: 320),
                                              curve: Curves.easeOutCubic,
                                              decoration: BoxDecoration(
                                                borderRadius: BorderRadius.circular(radius),
                                                boxShadow: [
                                                  BoxShadow(
                                                    color: (grad.on ? (_coverGlow ?? grad.color ?? grad.accent ?? s.primary) : Colors.black).withValues(
                                                      alpha: playing ? (grad.on ? .30 : .42) : (grad.on ? .12 : .20),
                                                    ),
                                                    blurRadius: playing ? 34 : 14,
                                                    offset: Offset(0, playing ? 16 : 8),
                                                  ),
                                                ],
                                              ),
                                              child: Stack(fit: StackFit.expand, children: [
                                                AnimatedSwitcher(
                                                  duration: const Duration(milliseconds: 280),
                                                  switchInCurve: Curves.easeOutCubic,
                                                  switchOutCurve: Curves.easeInCubic,
                                                  transitionBuilder: (child, anim) => FadeTransition(
                                                    opacity: anim,
                                                    child: ScaleTransition(
                                                      scale: Tween<double>(begin: 0.96, end: 1.0).animate(anim),
                                                      child: child,
                                                    ),
                                                  ),
                                                  child: KeyedSubtree(
                                                    key: ValueKey(m?.id ?? audio.current?.id ?? 'empty'),
                                                    child: _PlayerCoverArt(rawUrl: artRawUrl, radius: radius),
                                                  ),
                                                ),
                                                // «2×» while the cover is held
                                                ValueListenableBuilder<bool>(
                                                  valueListenable: audio.fast,
                                                  builder: (context, on, _) => IgnorePointer(
                                                    child: AnimatedOpacity(
                                                      opacity: on ? 1 : 0,
                                                      duration: const Duration(milliseconds: 150),
                                                      child: Align(
                                                        alignment: Alignment.topCenter,
                                                        child: Container(
                                                          margin: const EdgeInsets.only(top: 12),
                                                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                                          decoration: BoxDecoration(color: Colors.black.withValues(alpha: .55), borderRadius: BorderRadius.circular(999)),
                                                          child: const Row(mainAxisSize: MainAxisSize.min, children: [
                                                            Icon(Icons.fast_forward_rounded, color: Colors.white, size: 18),
                                                            SizedBox(width: 4),
                                                            Text('2×', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
                                                          ]),
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ]),
                                            ),
                                          ),
                                        );
                                      },
                                    ),
                                  ),
                                ),
                              ),
                            );
                          }

                          // Row 1 (Yandex Music style): Circular Artist Avatar + Title/Artist | Share + More
                          final isDark = Theme.of(context).brightness == Brightness.dark;
                          final avatarDim = layout.isUltraCompact ? 34.0 : 38.0;
                          final artistAvaUrl = _artistAvatarUrl ?? m?.artUri?.toString() ?? audio.current?.artwork;
                          final titleRow = Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                            GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: audio.current == null ? null : () => openArtist(context, audio.current!),
                              child: ClipOval(
                                child: SizedBox.square(
                                  dimension: avatarDim,
                                  child: (artistAvaUrl != null &&
                                          artistAvaUrl.isNotEmpty &&
                                          _canLoadBackdropArtUrl(artistAvaUrl))
                                      ? artImage(artistAvaUrl, size: avatarDim)
                                      : ColoredBox(
                                          color: isDark
                                              ? Colors.white.withValues(alpha: 0.12)
                                              : s.surfaceContainerHighest,
                                          child: Icon(
                                            Icons.person_rounded,
                                            size: avatarDim * 0.54,
                                            color: s.onSurfaceVariant,
                                          ),
                                        ),
                                ),
                              ),
                            ),
                            SizedBox(width: layout.isUltraCompact ? 9 : 11),
                            Expanded(
                              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: audio.current == null
                                      ? null
                                      : () => openAlbum(context, audio.current!),
                                  child: Marquee(
                                    m?.title ?? '',
                                    style: t.textTheme.titleLarge?.copyWith(
                                      fontWeight: FontWeight.w800,
                                      fontSize: layout.isUltraCompact ? 17.5 : (shortH ? 18.5 : 20),
                                      letterSpacing: -0.25,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 1),
                                GestureDetector(
                                  onTap: audio.current == null ? null : () => openArtist(context, audio.current!),
                                  child: Text(
                                    m?.artist ?? '',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: t.textTheme.bodyLarge?.copyWith(
                                      color: isDark
                                          ? Colors.white.withValues(alpha: 0.62)
                                          : s.onSurfaceVariant,
                                      fontWeight: FontWeight.w500,
                                      fontSize: layout.isUltraCompact ? 13.5 : 14.5,
                                    ),
                                  ),
                                ),
                              ]),
                            ),
                            const SizedBox(width: 4),
                            ClampedTextScale.chrome(
                              child: Row(mainAxisSize: MainAxisSize.min, children: [
                                IconButton(
                                  style: layout.compactIconButtonStyle(size: actionBtnDim - 4),
                                  tooltip: tr('Compartilhar'),
                                  iconSize: 21,
                                  onPressed: audio.current == null
                                      ? null
                                      : () {
                                          tick();
                                          unawaited(shareTrack(audio.current!));
                                        },
                                  icon: Icon(
                                    Icons.ios_share_rounded,
                                    color: isDark
                                        ? Colors.white.withValues(alpha: 0.78)
                                        : s.onSurfaceVariant,
                                  ),
                                ),
                                if (audio.current != null)
                                  IconButton(
                                    style: layout.compactIconButtonStyle(size: actionBtnDim - 4),
                                    tooltip: tr('Mais'),
                                    iconSize: 22,
                                    onPressed: () => showTrackMenu(context, audio.current!, extra: [
                                      (
                                        Icons.timer_outlined,
                                        _sleepTimerMenuLabel(),
                                        () async {
                                          await sleepTimerSheet(context);
                                          if (mounted) setState(() {});
                                        },
                                      ),
                                      (Icons.equalizer_rounded, tr('Equalizador'), () => equalizerSheet(context)),
                                    ]),
                                    icon: Icon(
                                      Icons.more_vert_rounded,
                                      color: isDark
                                          ? Colors.white.withValues(alpha: 0.78)
                                          : s.onSurfaceVariant,
                                    ),
                                  ),
                              ]),
                            ),
                          ]);

                          // Row 3 (Yandex Music style): Dislike | borderless Prev | Circle Play | borderless Next | Like
                          final transportRow = ClampedTextScale.chrome(
                            child: LayoutBuilder(
                              builder: (context, tc) {
                                final rowW = tc.maxWidth;
                                final veryShortH = h < 460;
                                final playSize = veryShortH
                                    ? (rowW * 0.16).clamp(44.0, 50.0)
                                    : (rowW * 0.205).clamp(54.0, shortH ? 64.0 : 72.0);
                                final skipDim = (rowW * 0.135).clamp(38.0, 50.0);
                                final skipIco = (skipDim * 0.68).clamp(26.0, 34.0);
                                final sideDim = (rowW * 0.12).clamp(34.0, 44.0);
                                final sideStyle = layout.compactIconButtonStyle(size: sideDim);
                                final skipStyle = IconButton.styleFrom(
                                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                  minimumSize: Size.square(skipDim),
                                  fixedSize: Size.square(skipDim),
                                  padding: EdgeInsets.zero,
                                  foregroundColor: isDark ? Colors.white : s.onSurface,
                                );
                                return Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  children: [
                                    IconButton(
                                      style: sideStyle,
                                      tooltip: tr('Não tenho interesse'),
                                      iconSize: (sideDim * 0.54).clamp(20.0, 24.0),
                                      onPressed: audio.current == null
                                          ? null
                                          : () async {
                                              final trk = audio.current!;
                                              if (!await showPolyConfirmDialog(
                                                context,
                                                title: tr('Ocultar a faixa da onda?'),
                                                message: tr('A faixa «{t}» não aparecerá mais na «Minha Onda».').replaceAll('{t}', trk.title),
                                              )) {
                                                return;
                                              }
                                              markTrackNotInterested(trk);
                                              if (context.mounted) {
                                                ScaffoldMessenger.of(context).showSnackBar(
                                                  SnackBar(content: Text(tr('Entendi, não aparecerá mais na onda'))),
                                                );
                                              }
                                              audio.skipToNext();
                                            },
                                      icon: Icon(
                                        Icons.heart_broken_outlined,
                                        color: isDark
                                            ? Colors.white.withValues(alpha: 0.68)
                                            : s.onSurfaceVariant,
                                      ),
                                    ),
                                    IconButton(
                                      style: skipStyle,
                                      iconSize: skipIco,
                                      onPressed: audio.skipToPrevious,
                                      icon: const Icon(Icons.skip_previous_rounded),
                                    ),
                                    _PlayPause(size: playSize, circleAlways: true),
                                    IconButton(
                                      style: skipStyle,
                                      iconSize: skipIco,
                                      onPressed: audio.skipToNext,
                                      icon: const Icon(Icons.skip_next_rounded),
                                    ),
                                    LikeButton(
                                      track: audio.current,
                                      iconSize: (sideDim * 0.56).clamp(21.0, 25.0),
                                      buttonSize: sideDim,
                                    ),
                                  ],
                                );
                              },
                            ),
                          );

                          // Row 4 (Yandex Music style): 3 signature translucent oval pill buttons
                          // [ Repeat ]   [ Lyrics (T≡) ]   [ Shuffle ]
                          Widget ymOvalPill({
                            required double width,
                            required double height,
                            required bool active,
                            required String tooltip,
                            required IconData icon,
                            required VoidCallback onTap,
                          }) {
                            final flow = isFlowSurfacePreset();
                            final flowInk = isDark
                                ? const Color(0xFFF6F6F8)
                                : const Color(0xFF101012);
                            final flowPaper = isDark
                                ? const Color(0xFF000000)
                                : const Color(0xFFF4F3EE);
                            final bg = flow
                                ? (active ? flowInk : flowPaper)
                                : (active
                                    ? (isDark
                                        ? Colors.white.withValues(alpha: 0.20)
                                        : s.primaryContainer)
                                    : (isDark
                                        ? Colors.white.withValues(alpha: 0.08)
                                        : s.surfaceContainerHighest.withValues(alpha: 0.72)));
                            final fg = flow
                                ? (active ? flowPaper : flowInk.withValues(alpha: 0.78))
                                : (active
                                    ? (isDark ? Colors.white : s.onPrimaryContainer)
                                    : (isDark
                                        ? Colors.white.withValues(alpha: 0.76)
                                        : s.onSurfaceVariant));
                            return Tooltip(
                              message: tooltip,
                              child: Material(
                                color: Colors.transparent,
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(999),
                                  onTap: onTap,
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 200),
                                    curve: Curves.easeOutCubic,
                                    width: width,
                                    height: height,
                                    decoration: BoxDecoration(
                                      color: bg,
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(
                                        color: flow
                                            ? (active
                                                ? flowInk
                                                : flowInk.withValues(alpha: isDark ? 0.14 : 0.12))
                                            : (isDark
                                                ? Colors.white.withValues(alpha: active ? 0.16 : 0.06)
                                                : s.outlineVariant.withValues(alpha: 0.25)),
                                        width: flow ? 1.0 : 0.8,
                                      ),
                                    ),
                                    child: Center(
                                      child: Icon(icon, size: 21, color: fg),
                                    ),
                                  ),
                                ),
                              ),
                            );
                          }

                          final utilityPillsRow = ClampedTextScale.chrome(
                            child: LayoutBuilder(
                              builder: (context, uc) {
                                final pillW = (uc.maxWidth * 0.225).clamp(58.0, 82.0);
                                final pillH = h < 460 ? 32.0 : (shortH ? 38.0 : 42.0);
                                return Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Builder(
                                      builder: (context) {
                                        Stream<LoopMode>? loopStream;
                                        LoopMode initialLoop = LoopMode.off;
                                        try {
                                          loopStream = audio.player.loopModeStream;
                                          initialLoop = audio.player.loopMode;
                                        } catch (_) {}
                                        return StreamBuilder<LoopMode>(
                                          stream: loopStream,
                                          initialData: initialLoop,
                                          builder: (context, lSnap) {
                                            final mode = lSnap.data ?? LoopMode.off;
                                            final on = mode != LoopMode.off;
                                            return ymOvalPill(
                                              width: pillW,
                                              height: pillH,
                                              active: on,
                                              tooltip: mode == LoopMode.one
                                                  ? tr('Repetir faixa')
                                                  : (mode == LoopMode.all
                                                      ? tr('Repetir fila')
                                                      : tr('Repetir')),
                                              icon: mode == LoopMode.one
                                                  ? Icons.repeat_one_rounded
                                                  : Icons.repeat_rounded,
                                              onTap: () {
                                                tick();
                                                final next = switch (mode) {
                                                  LoopMode.off => LoopMode.all,
                                                  LoopMode.all => LoopMode.one,
                                                  LoopMode.one => LoopMode.off,
                                                };
                                                try {
                                                  unawaited(audio.player.setLoopMode(next));
                                                } catch (_) {}
                                              },
                                            );
                                          },
                                        );
                                      },
                                    ),
                                    ValueListenableBuilder<int>(
                                      valueListenable: _tabIndex,
                                      builder: (context, curTab, _) {
                                        final lyricsOn = curTab == 1;
                                        return ymOvalPill(
                                          width: pillW,
                                          height: pillH,
                                          active: lyricsOn,
                                          tooltip: tr('Letra'),
                                          icon: lyricsOn
                                              ? Icons.lyrics_rounded
                                              : Icons.lyrics_outlined,
                                          onTap: () {
                                            tick();
                                            if (lyricsOn) {
                                              _tabIndex.value = 0;
                                            } else {
                                              _tabIndex.value = 1;
                                              _scrollToTabs();
                                            }
                                          },
                                        );
                                      },
                                    ),
                                    ValueListenableBuilder<bool>(
                                      valueListenable: audio.shuffleOn,
                                      builder: (context, shufOn, _) => ymOvalPill(
                                        width: pillW,
                                        height: pillH,
                                        active: shufOn,
                                        tooltip: tr('Aleatório'),
                                        icon: Icons.shuffle_rounded,
                                        onTap: () {
                                          tick();
                                          audio.toggleShuffle();
                                        },
                                      ),
                                    ),
                                  ],
                                );
                              },
                            ),
                          );

                          final scrubber = SnippetScrubber(key: ValueKey('sn${audio.current?.url}'), track: audio.current);

                          // Side-by-side 2-pane player for landscape phones & wide short viewports.
                          if (twoPane) {
                            final leftPaneSide = math.min((w - hPad * 2) * 0.40, h - 58.0).clamp(112.0, 340.0);
                            return Padding(
                              padding: EdgeInsets.fromLTRB(hPad, 2, hPad, 8),
                              child: Column(
                                children: [
                                  topBar,
                                  const SizedBox(height: 6),
                                  Expanded(
                                    child: Row(
                                      crossAxisAlignment: CrossAxisAlignment.center,
                                      children: [
                                        SizedBox(
                                          width: leftPaneSide,
                                          child: Center(child: buildCover(leftPaneSide)),
                                        ),
                                        const SizedBox(width: 20),
                                        Expanded(
                                          child: NotificationListener<ScrollNotification>(
                                            onNotification: _onScrollNotification,
                                            child: ListView(
                                              controller: _scrollCtrl,
                                              physics: const AlwaysScrollableScrollPhysics(parent: ClampingScrollPhysics()),
                                              padding: const EdgeInsets.only(bottom: 16),
                                              children: [
                                                titleRow,
                                                const SizedBox(height: 10),
                                                scrubber,
                                                const SizedBox(height: 10),
                                                transportRow,
                                                const SizedBox(height: 12),
                                                utilityPillsRow,
                                                const SizedBox(height: 16),
                                                KeyedSubtree(
                                                  key: _tabsSectionKey,
                                                  child: PlayerTabs(
                                                    initialTab: widget.initialTab,
                                                    tabController: _tabIndex,
                                                    dockStyle: true,
                                                    lyricsCornerSlot: _lyricsCornerSlot,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            );
                          }

                          // Single-column portrait & narrow split-screen layout.
                          final colMaxW = math.min(w, layout.readableMaxWidth);
                          final innerW = math.max(180.0, colMaxW - hPad * 2);
                          final veryShortH = h < 460;
                          final chromeReserve = veryShortH ? 300.0 : (h < 520 ? 312.0 : (h < 700 ? 356.0 : 384.0));
                          final heightBudget = (h - chromeReserve).clamp(veryShortH ? 64.0 : 116.0, 392.0);
                          final coverSide = math.min(innerW, heightBudget);
                          final vGap = veryShortH ? 4.0 : (h < 560 ? 8.0 : (shortH ? 12.0 : 14.0));

                          return Center(
                            child: ConstrainedBox(
                              constraints: BoxConstraints(maxWidth: layout.readableMaxWidth),
                              child: NotificationListener<ScrollNotification>(
                                onNotification: _onScrollNotification,
                                child: ListView(
                                  controller: _scrollCtrl,
                                  physics: const AlwaysScrollableScrollPhysics(parent: ClampingScrollPhysics()),
                                  padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 28),
                                  children: [
                                    topBar,
                                    SizedBox(height: veryShortH ? 4 : (h < 560 ? 6 : 10)),
                                    buildCover(coverSide),
                                    SizedBox(height: veryShortH ? 6 : (h < 560 ? 12 : (shortH ? 14 : 20))),
                                    titleRow,
                                    SizedBox(height: vGap),
                                    scrubber,
                                    SizedBox(height: vGap),
                                    transportRow,
                                    SizedBox(height: veryShortH ? 6 : (h < 560 ? 12 : 16)),
                                    utilityPillsRow,
                                    SizedBox(height: veryShortH ? 10 : (h < 560 ? 14 : 20)),
                                    KeyedSubtree(
                                      key: _tabsSectionKey,
                                      child: PlayerTabs(
                                        initialTab: widget.initialTab,
                                        tabController: _tabIndex,
                                        dockStyle: true,
                                        lyricsCornerSlot: _lyricsCornerSlot,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                    ),
                    ValueListenableBuilder<WidgetBuilder?>(
                      valueListenable: _lyricsCornerSlot,
                      builder: (context, builder, _) {
                        if (builder == null) return const SizedBox.shrink();
                        return Positioned(
                          right: 14,
                          bottom: MediaQuery.paddingOf(context).bottom + 14,
                          child: builder(context),
                        );
                      },
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    ),
    ),
    );
  }
}

String _sleepTimerMenuLabel() {
  final base = tr('Timer de sono');
  final at = audio.sleepAt;
  if (at != null) {
    final h = at.hour.toString().padLeft(2, '0');
    final m = at.minute.toString().padLeft(2, '0');
    return '$base · ${tr('Até {t}').replaceAll('{t}', '$h:$m')}';
  }
  final n = audio.sleepAfterTracks;
  if (n != null) return '$base · ${tr('Mais {n} faixa(s)').replaceAll('{n}', '$n')}';
  return base;
}

// ───────────────────────────────────────── M3 Expressive wavy progress (draggable)
class WavyScrubber extends StatefulWidget {
  const WavyScrubber({super.key, this.hot, this.hotLabel, this.onHot});
  /// The hottest stretch (0..1 of the track), drawn flush on the line; tap its pill for [onHot].
  final (double, double)? hot;
  final String? hotLabel;
  final VoidCallback? onHot;
  @override
  State<WavyScrubber> createState() => _WavyScrubberState();
}

class _WavyScrubberState extends State<WavyScrubber> with SingleTickerProviderStateMixin {
  late final AnimationController phase = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100));
  StreamSubscription<bool>? _playingSub;
  bool _playing = false;
  double? dragging;

  @override
  void initState() {
    super.initState();
    _playing = audio.player.playing;
    _syncWaveTicker();
    animQuality.addListener(_onAnimQualityChanged);
    _playingSub = audio.player.playingStream.distinct().listen((p) {
      if (p == _playing) return;
      _playing = p;
      _syncWaveTicker();
      if (mounted) setState(() {});
    });
  }

  void _onAnimQualityChanged() {
    _syncWaveTicker();
    if (mounted) setState(() {});
  }

  void _syncWaveTicker() {
    final shouldAnimate = _playing && animQuality.value != AnimationQuality.off;
    if (shouldAnimate) {
      if (!phase.isAnimating) phase.repeat();
    } else {
      if (phase.isAnimating) phase.stop();
    }
  }

  @override
  void dispose() {
    _playingSub?.cancel();
    animQuality.removeListener(_onAnimQualityChanged);
    phase.dispose();
    super.dispose();
  }

  String fmt(Duration d) => '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    const timeFeatures = [FontFeature.tabularFigures()];
    final activeTrack = isDark ? Colors.white.withValues(alpha: 0.92) : s.onSurface;
    final baseTrack = isDark
        ? Colors.white.withValues(alpha: 0.22)
        : s.onSurface.withValues(alpha: 0.18);
    final hotTrack = Color.lerp(s.primary, Colors.white, 0.22)!.withValues(alpha: 0.85);
    return StreamBuilder<Duration>(
      stream: audio.player.positionStream,
      initialData: audio.player.position,
      builder: (context, snap) {
        final pDur = audio.player.duration;
        final mDur = audio.mediaItem.valueOrNull?.duration;
        final cur = audio.current;
        final tDur = (cur != null && cur.durationSec > 0)
            ? Duration(milliseconds: (cur.durationSec * 1000).round())
            : null;
        final total = (pDur != null && pDur > Duration.zero)
            ? pDur
            : ((mDur != null && mDur > Duration.zero) ? mDur : (tDur ?? Duration.zero));
        final canSeek = total.inMilliseconds > 0;
        final pos = snap.data ?? Duration.zero;
        final frac = dragging ?? (canSeek ? pos.inMilliseconds / total.inMilliseconds : 0.0).clamp(0.0, 1.0);
        final playing = _playing && animQuality.value != AnimationQuality.off;
        final hot = widget.hot;
        return Column(children: [
          LayoutBuilder(builder: (context, c) {
            final w = math.max(1.0, c.maxWidth);
            void at(double x) {
              if (!canSeek) return;
              setState(() => dragging = (x / w).clamp(0.0, 1.0));
            }
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragStart: canSeek ? (d) => at(d.localPosition.dx) : null,
              onHorizontalDragUpdate: canSeek ? (d) => at(d.localPosition.dx) : null,
              onHorizontalDragEnd: canSeek
                  ? (_) {
                      if (dragging != null) audio.seek(total * dragging!);
                      setState(() => dragging = null);
                    }
                  : null,
              onHorizontalDragCancel: () => setState(() => dragging = null),
              onTapUp: canSeek
                  ? (d) => audio.seek(total * (d.localPosition.dx / w).clamp(0.0, 1.0))
                  : null,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: SizedBox(
                  height: 22,
                  width: double.infinity,
                  child: RepaintBoundary(
                    child: CustomPaint(
                      painter: isFlowSurfacePreset()
                          ? _FlowGlowingStripPainter(
                              frac: frac,
                              isLight: !isDark,
                              scrubbing: dragging != null,
                              hot: hot,
                            )
                          : _WavePainter(
                              frac: frac,
                              phaseListenable: phase,
                              playing: playing,
                              active: activeTrack,
                              track: baseTrack,
                              hotColor: hotTrack,
                              hot: hot,
                              scrubbing: dragging != null,
                            ),
                    ),
                  ),
                ),
              ),
            );
          }),
          const SizedBox(height: 1),
          ClampedTextScale.chrome(
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 20),
              child: Row(children: [
                Text(
                  fmt(total * frac),
                  style: TextStyle(
                    color: isDark
                        ? Colors.white.withValues(alpha: 0.62)
                        : s.onSurfaceVariant.withValues(alpha: 0.78),
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    fontFeatures: timeFeatures,
                  ),
                ),
                const Spacer(),
                Text(
                  fmt(total),
                  style: TextStyle(
                    color: isDark
                        ? Colors.white.withValues(alpha: 0.62)
                        : s.onSurfaceVariant.withValues(alpha: 0.78),
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    fontFeatures: timeFeatures,
                  ),
                ),
              ]),
            ),
          ),
        ]);
      },
    );
  }
}

class _WavePainter extends CustomPainter {
  _WavePainter({
    required this.frac,
    required this.phaseListenable,
    required this.playing,
    required this.active,
    required this.track,
    required this.hotColor,
    this.hot,
    this.scrubbing = false,
  }) : super(repaint: phaseListenable);

  final double frac;
  final Animation<double> phaseListenable;
  final bool playing;
  final Color active, track, hotColor;
  final (double, double)? hot;
  final bool scrubbing;

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height / 2;
    final x = (size.width * frac).clamp(0.0, size.width).toDouble();
    final strokeW = scrubbing ? 3.4 : 2.5;
    final thumbR = scrubbing ? 6.8 : 5.2;

    // 1. Full background remaining track
    canvas.drawLine(
      Offset(0, cy),
      Offset(size.width, cy),
      Paint()
        ..color = track
        ..strokeWidth = strokeW
        ..strokeCap = StrokeCap.round,
    );

    // 2. Crisp straight elapsed track (Yandex Music style)
    if (x > 1.0) {
      canvas.drawLine(
        Offset(0, cy),
        Offset(x, cy),
        Paint()
          ..color = active
          ..strokeWidth = strokeW
          ..strokeCap = StrokeCap.round,
      );
    }

    // 3. Clean circular thumb dot
    final thumbX = x.clamp(thumbR, math.max(thumbR, size.width - thumbR)).toDouble();
    canvas.drawCircle(
      Offset(thumbX, cy),
      thumbR,
      Paint()..color = active,
    );
  }

  @override
  bool shouldRepaint(_WavePainter o) =>
      o.frac != frac ||
      o.playing != playing ||
      o.phaseListenable != phaseListenable ||
      o.hot != hot ||
      o.scrubbing != scrubbing ||
      o.active != active ||
      o.track != track ||
      o.hotColor != hotColor;
}

/// Flow Surface default glowing-strip progress bar painter matching Desktop:
/// - Dark theme (`#000000`): luminous spectral thermal strip (`kFlowSpectralColors`) +
///   soft glow + white horizontal capsule playhead.
/// - Light theme (`#F4F3EE`): pure matte BLACK (`#101012`) strip + subtle ink shadow +
///   black horizontal capsule playhead.
class _FlowGlowingStripPainter extends CustomPainter {
  const _FlowGlowingStripPainter({
    required this.frac,
    required this.isLight,
    this.scrubbing = false,
    this.hot,
  });

  final double frac;
  final bool isLight;
  final bool scrubbing;
  final (double, double)? hot;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 1 || size.height <= 1) return;
    final p = frac.clamp(0.0, 1.0);
    final cy = size.height * 0.5;
    final trackH = scrubbing ? 4.4 : 3.0;
    final r = Radius.circular(trackH * 0.5);
    final top = cy - trackH * 0.5;
    final railBase = isLight ? const Color(0xFF101012) : Colors.white;
    final fillW = size.width * p;

    // 1. Unplayed rail
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(0, top, size.width, trackH), r),
      Paint()..color = railBase.withValues(alpha: isLight ? 0.14 : 0.13),
    );

    // Optional hot-snippet range highlight
    final h = hot;
    if (h != null && h.$2 > h.$1) {
      final sx = size.width * h.$1.clamp(0.0, 1.0);
      final ex = size.width * h.$2.clamp(0.0, 1.0);
      if (ex > sx + 1.0) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromLTWH(sx, top, ex - sx, trackH), r),
          Paint()..color = railBase.withValues(alpha: 0.24),
        );
      }
    }

    // 2. Played glowing strip
    if (p > 0.0005 && fillW > 0.5) {
      if (isLight) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(0, top + 0.6, fillW, trackH + 1.2),
            r,
          ),
          Paint()
            ..color = const Color(0xFF101012).withValues(alpha: scrubbing ? 0.22 : 0.14)
            ..maskFilter = MaskFilter.blur(BlurStyle.normal, scrubbing ? 4.5 : 3.0),
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromLTWH(0, top, fillW, trackH), r),
          Paint()..color = const Color(0xFF101012),
        );
      } else {
        final shader = ui.Gradient.linear(
          Offset(0, cy),
          Offset(size.width, cy),
          kFlowSpectralColors,
          const [0.0, 0.22, 0.45, 0.66, 0.84, 1.0],
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(0, top + 0.6, fillW, trackH + 1.8),
            r,
          ),
          Paint()
            ..shader = shader
            ..maskFilter = MaskFilter.blur(BlurStyle.normal, scrubbing ? 5.5 : 4.0)
            ..color = Colors.white.withValues(alpha: scrubbing ? 0.48 : 0.34),
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromLTWH(0, top, fillW, trackH), r),
          Paint()..shader = shader,
        );
      }

      // 3. Horizontal capsule playhead dot
      final capW = scrubbing ? 11.5 : 9.0;
      final capH = scrubbing ? 6.4 : 5.0;
      final capLeft = (fillW - capW * 0.5)
          .clamp(0.0, math.max(0.0, size.width - capW))
          .toDouble();
      final capRect = RRect.fromRectAndRadius(
        Rect.fromLTWH(capLeft, cy - capH * 0.5, capW, capH),
        Radius.circular(capH * 0.5),
      );
      final headColor = isLight ? const Color(0xFF101012) : Colors.white;
      canvas.drawRRect(
        capRect,
        Paint()
          ..color = headColor.withValues(alpha: isLight ? 0.24 : 0.44)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, scrubbing ? 4.2 : 3.0),
      );
      canvas.drawRRect(capRect, Paint()..color = headColor);
    }
  }

  @override
  bool shouldRepaint(covariant _FlowGlowingStripPainter oldDelegate) =>
      (oldDelegate.frac - frac).abs() > 0.0004 ||
      oldDelegate.isLight != isLight ||
      oldDelegate.scrubbing != scrubbing ||
      oldDelegate.hot != hot;
}

String sourceName(String s) => switch (s) {
      'youtube' => 'YouTube',
      'bandcamp' => 'Bandcamp',
      'spotify' => 'Spotify',
      'local' => tr('no dispositivo'),
      _ => 'SoundCloud',
    };

/// The player's full-width cover: the largest size the CDN offers (lists keep 800 px).
String? _bigCover(String? url) => url?.replaceFirst('=w800-h800-', '=w1200-h1200-');
