import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:waveform/ambient_pulse.dart';
import 'package:waveform/anim_settings.dart';
import 'package:waveform/app_gradient.dart';
import 'package:waveform/art.dart' show desktopSkiaCacheBytesForQuality;
import 'package:waveform/audio.dart';
import 'package:waveform/desktop/desktop_home_view.dart';
import 'package:waveform/desktop/desktop_library_view.dart';
import 'package:waveform/desktop/desktop_motion.dart';
import 'package:waveform/desktop/desktop_shell.dart';
import 'package:waveform/desktop/desktop_theme_tokens.dart';
import 'package:waveform/desktop/win_platform_service.dart';
import 'package:waveform/i18n.dart';
import 'package:waveform/import_page.dart';
import 'package:waveform/lyric_hit.dart'
    show
        LyricsData,
        clearLyricsMemoryCache,
        peekLyricsAlt,
        seedLyricsMemoryCache;
import 'package:waveform/marquee.dart';
import 'package:waveform/smart_wave.dart';
import 'package:waveform/src/rust/api/core.dart';
import 'package:waveform/src/rust/api/library.dart';
import 'package:waveform/src/rust/frb_generated.dart';
import 'package:waveform/theme.dart';
import 'package:waveform/wave_sheet.dart' show StreakFireIcon;
import 'support/web_core.dart';

class _TestPlayerAudioPlayer implements AudioPlayer, PolyPlayerView {
  final StreamController<Duration> _posCtrl =
      StreamController<Duration>.broadcast();
  final StreamController<Duration?> _durCtrl =
      StreamController<Duration?>.broadcast();
  final StreamController<bool> _playCtrl = StreamController<bool>.broadcast();
  final StreamController<LoopMode> _loopCtrl =
      StreamController<LoopMode>.broadcast();
  bool mockPlaying = true;
  LoopMode mockLoop = LoopMode.off;

  @override
  Stream<Duration> get positionStream async* {
    yield const Duration(seconds: 42);
    yield* _posCtrl.stream;
  }

  @override
  Stream<Duration?> get durationStream async* {
    yield const Duration(seconds: 195);
    yield* _durCtrl.stream;
  }

  @override
  Stream<bool> get playingStream async* {
    yield mockPlaying;
    yield* _playCtrl.stream;
  }

  @override
  Stream<LoopMode> get loopModeStream async* {
    yield mockLoop;
    yield* _loopCtrl.stream;
  }

  @override
  Stream<int?> get currentIndexStream async* {
    yield 0;
  }

  @override
  Duration? get duration => const Duration(seconds: 195);

  @override
  Duration get position => const Duration(seconds: 42);

  @override
  Duration get bufferedPosition => const Duration(seconds: 120);

  @override
  bool get playing => mockPlaying;

  @override
  int? get currentIndex => 0;

  @override
  double get speed => 1.0;

  @override
  LoopMode get loopMode => mockLoop;

  @override
  bool get hasNext => true;

  @override
  bool get hasPrevious => true;

  @override
  Future<void> play() async {
    mockPlaying = true;
    _playCtrl.add(true);
  }

  @override
  Future<void> pause() async {
    mockPlaying = false;
    _playCtrl.add(false);
  }

  @override
  Future<void> stop() async {
    mockPlaying = false;
    _playCtrl.add(false);
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TestPlayerAudioHandler extends BaseAudioHandler
    with QueueHandler, SeekHandler
    implements PolyAudioHandler {
  @override
  final ValueNotifier<ShuffleMode> shuffleShown = ValueNotifier(ShuffleMode.off);
  @override
  bool isSuggested(Track t) => false;
  @override
  Track? remoteTrack;
  _TestPlayerAudioHandler(Track track) : tracks = [track, track] {
    final items = tracks.map(toItem).toList();
    queue.add(items);
    mediaItem.add(items.first);
  }

  final _TestPlayerAudioPlayer _p = _TestPlayerAudioPlayer();

  @override
  PolyPlayerView get player => _p;

  @override
  int windowStart = 0;

  @override
  int get globalIndex => 0;

  @override
  List<Track> get queueFromWindow => tracks;

  @override
  List<Track> tracks;

  @override
  Track? get current => tracks.isEmpty ? null : tracks.first;

  @override
  final ValueNotifier<bool> shuffleOn = ValueNotifier<bool>(false);

  @override
  final ValueNotifier<bool> fast = ValueNotifier<bool>(false);

  @override
  final ValueNotifier<double> masterVolume = ValueNotifier<double>(1.0);

  @override
  final ValueNotifier<bool> muted = ValueNotifier<bool>(false);

  @override
  Future<void> toggleMute() async => muted.value = !muted.value;

  @override
  DateTime? sleepAt;

  @override
  int? sleepAfterTracks;

  @override
  bool isWave = true;

  @override
  String? loopKey;

  @override
  bool loopOn(Track t) => loopKey == '${t.source}:${t.id}';

  @override
  Future<void> toggleShuffle() async => shuffleOn.value = !shuffleOn.value;

  @override
  Future<void> cycleRepeat() async {
    _p.mockLoop = _p.mockLoop == LoopMode.off ? LoopMode.one : LoopMode.off;
    _p._loopCtrl.add(_p.mockLoop);
  }

  @override
  Future<void> setMasterVolume(double v) async =>
      masterVolume.value = v.clamp(0.0, 1.0);

  int prevCalls = 0;
  int nextCalls = 0;

  @override
  Future<void> skipToPrevious() async {
    prevCalls++;
  }

  @override
  Future<void> skipToNext() async {
    nextCalls++;
  }

  @override
  Future<void> play() => _p.play();

  @override
  Future<void> pause() => _p.pause();

  @override
  Future<void> seek(Duration position) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeWave3Core extends WebRustCore {
  final Map<String, String> settings = {};
  final Set<String> nopeKeys = {};

  static const Track _sampleTrack = Track(
    source: 'soundcloud',
    id: 'wave3-smoke-1',
    title: 'Midnight Signal',
    artist: 'Poly Synth',
    artwork: null,
    durationSec: 195.0,
    url: 'http://127.0.0.1:0/wave3-smoke-1',
  );

  @override
  Future<String?> crateApiLibraryGetSetting({required String key}) async =>
      settings[key];

  @override
  Future<void> crateApiLibrarySetSetting({
    required String key,
    required String value,
  }) async {
    settings[key] = value;
  }

  @override
  Future<void> crateApiLibraryNotInterested({
    required String source,
    required String id,
  }) async {
    nopeKeys.add('$source:$id');
  }

  @override
  Future<String> crateApiLibrarySyncExport({required String key}) async =>
      key == 'nope' ? nopeKeys.join('\n') : '';

  @override
  Future<List<Track>> crateApiLibraryFavorites() async => const [_sampleTrack];

  @override
  Future<List<String>> crateApiLibraryFavoritesOrder() async => const [];

  @override
  Future<bool> crateApiLibraryIsFavorite({
    required String source,
    required String id,
  }) async =>
      source == _sampleTrack.source && id == _sampleTrack.id;

  List<PlaylistInfo>? playlistsOverride;

  @override
  Future<List<PlaylistInfo>> crateApiLibraryPlaylists() async =>
      playlistsOverride ??
      const [
        PlaylistInfo(
          id: 'pl_wave3_1',
          name: 'Night Drive',
          tracks: [_sampleTrack],
        ),
      ];

  @override
  Future<List<Track>> crateApiLibraryCachedWave() async => const [];

  @override
  Future<List<Track>> crateApiLibraryMyWave() async => const [_sampleTrack];

  @override
  Future<List<FollowedArtist>> crateApiLibraryFollowed() async => const [];

  @override
  Future<Stats> crateApiLibraryStats() async =>
      const Stats(plays: 12, hours: 1.5);

  @override
  Future<List<(String, int)>> crateApiLibraryTopArtists({
    required int limit,
  }) async =>
      const [('Poly Synth', 12)];

  @override
  Future<List<String>> crateApiLibrarySearchHistory() async => const [];

  @override
  Future<Snippet?> crateApiCoreSnippet({
    required String source,
    required String id,
    required double durationSec,
  }) async =>
      Snippet(
        bins: Float32List(10),
        startSec: 59.0,
        endSec: 89.0,
        label: 'Peak',
      );

  @override
  Future<SongLyrics?> crateApiLibraryLyrics({
    required String title,
    required String artist,
    required double durationSec,
  }) async {
    if (title == 'Midnight Signal') {
      return const SongLyrics(
        plain: 'Neon sky above the road\nKeep the engine running slow',
        synced: [
          LyricLine(timeSec: 5.0, text: 'Neon sky above the road'),
          LyricLine(timeSec: 12.0, text: 'Keep the engine running slow'),
        ],
        instrumental: false,
      );
    }
    return null;
  }
}

void main() {
  late _FakeWave3Core fakeCore;

  setUpAll(() {
    fakeCore = _FakeWave3Core();
    RustLib.initMock(api: fakeCore);
  });

  setUp(() {
    clearLyricsMemoryCache();
    fakeCore.settings.clear();
    fakeCore.nopeKeys.clear();
    appLang.value = 'pt';
    waveShowStreak.value = false;
    waveStreak.value = const WaveStreakState();
    waveMood.value = 0;
    waveCharacter.value = 0;
  });

  tearDown(() {
    appLang.value = 'pt';
    waveShowStreak.value = false;
    waveStreak.value = const WaveStreakState();
    waveMood.value = 0;
    waveCharacter.value = 0;
    debugDefaultTargetPlatformOverride = null;
  });

  group('Wave 3 Desktop fixes regression suite', () {
    testWidgets(
      'DesktopTokens.dialogSurface and menuSurface remain opaque (a == 1.0) under glassTheme',
      (tester) async {
        late Color dialogBg;
        late Color menuBg;
        late RoundedRectangleBorder dShape;
        late RoundedRectangleBorder mShape;

        await tester.pumpWidget(
          MaterialApp(
            theme: glassTheme(polyTheme(resolveAccentColor('violet'))),
            home: Builder(
              builder: (ctx) {
                dialogBg = DesktopTokens.dialogSurface(ctx);
                menuBg = DesktopTokens.menuSurface(ctx);
                dShape = DesktopTokens.dialogShape(ctx);
                mShape = DesktopTokens.menuShape(ctx);
                return const SizedBox.shrink();
              },
            ),
          ),
        );

        expect(dialogBg.a, closeTo(1.0, 1e-6));
        expect(menuBg.a, closeTo(1.0, 1e-6));
        expect(dShape, isA<RoundedRectangleBorder>());
        expect(mShape, isA<RoundedRectangleBorder>());
      },
    );

    testWidgets(
      'DesktopHomeView hides streak fire pill when waveShowStreak is false even if streak == 5, and shows when true',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final nav = DesktopNavController();
        addTearDown(nav.dispose);

        waveStreak.value = const WaveStreakState(streak: 5, best: 9);
        waveShowStreak.value = false;

        final errors = <FlutterErrorDetails>[];
        final prevOnError = FlutterError.onError;
        FlutterError.onError = errors.add;
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;

        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: polyTheme(resolveAccentColor('violet')),
              home: Scaffold(
                body: DesktopHomeView(nav: nav),
              ),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));

          expect(find.text('Minha Onda'), findsOneWidget);
          expect(find.byType(StreakFireIcon), findsNothing);
          expect(find.text('5'), findsNothing);

          waveShowStreak.value = true;
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));

          expect(find.byType(StreakFireIcon), findsOneWidget);
          expect(find.text('5'), findsOneWidget);

          waveShowStreak.value = false;
          await tester.pump();

          expect(find.byType(StreakFireIcon), findsNothing);
          expect(find.text('5'), findsNothing);
          expect(tester.takeException(), isNull);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(seconds: 3));
        } finally {
          FlutterError.onError = prevOnError;
          debugDefaultTargetPlatformOverride = null;
        }

        expect(
          errors,
          isEmpty,
          reason: errors.map((e) => e.exceptionAsString()).join('\n'),
        );
      },
    );

    testWidgets(
      'DesktopHomeView does not render «Configurar onda» (Icons.tune_rounded) button on Minha Onda banner',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final nav = DesktopNavController();
        addTearDown(nav.dispose);

        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: polyTheme(resolveAccentColor('violet')),
              home: Scaffold(
                body: DesktopHomeView(nav: nav),
              ),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));

          expect(find.text('Minha Onda'), findsOneWidget);
          expect(find.byIcon(Icons.tune_rounded), findsNothing);
          expect(find.byTooltip('Configurar onda'), findsNothing);
          expect(tester.takeException(), isNull);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(seconds: 3));
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    testWidgets(
      'openImport inside DesktopNavScope opens opaque centered Dialog (<=540px) and Esc dismisses it',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final nav = DesktopNavController();
        addTearDown(nav.dispose);

        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: glassTheme(polyTheme(resolveAccentColor('violet'))),
              home: DesktopNavScope(
                nav: nav,
                child: Scaffold(
                  body: Builder(
                    builder: (ctx) => Center(
                      child: ElevatedButton(
                        onPressed: () => openImport(ctx),
                        child: const Text('Open Import'),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          await tester.tap(find.text('Open Import'));
          await tester.pumpAndSettle();

          expect(find.byType(Dialog), findsOneWidget);
          expect(find.byType(Scaffold), findsOneWidget);
          expect(find.text('Transferir música'), findsOneWidget);

          final dialog = tester.widget<Dialog>(find.byType(Dialog));
          expect(dialog.backgroundColor, isNotNull);
          expect(dialog.backgroundColor!.a, closeTo(1.0, 1e-6));

          final dialogSurfaceFinder = find
              .descendant(
                of: find.byType(Dialog),
                matching: find.byType(Material),
              )
              .first;
          final dialogRect = tester.getRect(dialogSurfaceFinder);
          expect(dialogRect.width, lessThanOrEqualTo(540));
          expect(dialogRect.center.dx, closeTo(640, 1.0));

          final innerCs = Theme.of(
            tester.element(find.text('Transferir música')),
          ).colorScheme;
          expect(innerCs.surfaceContainerLowest.a, closeTo(1.0, 1e-6));
          expect(innerCs.surfaceContainerLow.a, closeTo(1.0, 1e-6));
          expect(innerCs.surfaceContainer.a, closeTo(1.0, 1e-6));
          expect(innerCs.surfaceContainerHigh.a, closeTo(1.0, 1e-6));
          expect(innerCs.surfaceContainerHighest.a, closeTo(1.0, 1e-6));

          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();

          expect(find.byType(Dialog), findsNothing);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(seconds: 3));
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    testWidgets(
      'openImport onboarding dialog saves import_offered when dismissed via Esc',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final nav = DesktopNavController();
        addTearDown(nav.dispose);

        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: glassTheme(polyTheme(resolveAccentColor('violet'))),
              home: DesktopNavScope(
                nav: nav,
                child: Scaffold(
                  body: Builder(
                    builder: (ctx) => Center(
                      child: ElevatedButton(
                        onPressed: () => openImport(ctx, onboarding: true),
                        child: const Text('Open Onboarding Import'),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          await tester.tap(find.text('Open Onboarding Import'));
          await tester.pumpAndSettle();

          expect(find.byType(Dialog), findsOneWidget);
          expect(find.text('Pular'), findsOneWidget);

          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();

          expect(find.byType(Dialog), findsNothing);
          expect(fakeCore.settings['import_offered'], '1');

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(seconds: 3));
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    test('smoothAmbientTone clamps bright white and neon colors to eye-safe tones', () {
      for (final raw in const [
        Color(0xFFFFFFFF),
        Color(0xFFFFFF00),
        Color(0xFF00FF88),
        Color(0xFF000000),
      ]) {
        final safe = smoothAmbientTone(raw);
        final hsl = HSLColor.fromColor(safe);
        expect(hsl.lightness, lessThanOrEqualTo(0.42));
        expect(hsl.lightness, greaterThanOrEqualTo(0.05));
        expect(hsl.saturation, lessThanOrEqualTo(0.65));
      }
    });

    test('white and near-white seeds produce neutral containers and dark surfaces without blue bleed', () {
      for (final neutralSeed in const [Color(0xFFFFFFFF), Color(0xFFF5F4FF)]) {
        final cs = polyTheme(neutralSeed).colorScheme;
        for (final c in [
          cs.primaryContainer,
          cs.secondaryContainer,
          cs.tertiaryContainer,
          cs.surfaceContainerLowest,
          cs.surfaceContainerLow,
          cs.surfaceContainer,
          cs.surfaceContainerHigh,
          cs.surfaceContainerHighest,
        ]) {
          expect(
            HSVColor.fromColor(c).saturation,
            lessThan(0.08),
            reason: 'Expected low chroma for $c derived from $neutralSeed',
          );
        }
      }

      final blueCs = polyTheme(const Color(0xFF004DFF)).colorScheme;
      expect(blueCs.primary, const Color(0xFF004DFF));
      expect(HSVColor.fromColor(blueCs.primaryContainer).saturation, greaterThan(0.45));
    });

    test('PolyAudioHandler.clampManualSeekPosition keeps seeks safely inside track EOF', () {
      expect(
        PolyAudioHandler.clampManualSeekPosition(
          Duration.zero,
          const Duration(seconds: 195),
        ),
        Duration.zero,
      );
      expect(
        PolyAudioHandler.clampManualSeekPosition(
          const Duration(seconds: 195),
          const Duration(seconds: 195),
        ),
        const Duration(milliseconds: 193800),
      );
      expect(
        PolyAudioHandler.clampManualSeekPosition(
          const Duration(seconds: 42),
          const Duration(seconds: 195),
        ),
        const Duration(seconds: 42),
      );
    });

    testWidgets(
      'WinPlatformService unfocused state pauses AmbientPulse while keeping visible DesktopShell tickers active, and minimizing or hiding mutes tickers until restored',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final winSvc = WinPlatformService.instance;
        winSvc.debugResetWindowState();
        AmbientPulse.instance.setPaused(false);
        addTearDown(() {
          winSvc.debugResetWindowState();
          AmbientPulse.instance.setPaused(false);
          debugDefaultTargetPlatformOverride = null;
        });

        appGradient.value = const AppGradient();
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: polyTheme(resolveAccentColor('violet')),
              home: const DesktopShell(),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));

          expect(winSvc.windowFocused.value, isTrue);
          expect(winSvc.shouldRunAmbientMotion, isTrue);
          expect(AmbientPulse.instance.isPaused, isFalse);

          // Unfocused while visible: ambient background stops, UI tickers remain active.
          await winSvc.debugHandleMethodCall(
            const MethodCall('onWindowStateChanged', {
              'maximized': false,
              'minimized': false,
              'focused': false,
            }),
          );
          await tester.pump();

          expect(winSvc.windowFocused.value, isFalse);
          expect(winSvc.isWindowVisible, isTrue);
          expect(winSvc.isWindowForeground, isFalse);
          expect(winSvc.shouldRunAmbientMotion, isFalse);
          expect(AmbientPulse.instance.isPaused, isTrue);
          final unfocusedTicker = tester.widget<TickerMode>(
            find
                .descendant(
                  of: find.byType(DesktopShell),
                  matching: find.byType(TickerMode),
                )
                .first,
          );
          expect(unfocusedTicker.enabled, isTrue);
          expect(
            TickerMode.valuesOf(
              tester.element(find.byType(DesktopHomeView)),
            ).enabled,
            isTrue,
          );

          // Minimized: window is no longer visible, so tickers mute.
          await winSvc.debugHandleMethodCall(
            const MethodCall('onWindowStateChanged', {
              'maximized': false,
              'minimized': true,
              'focused': false,
            }),
          );
          await tester.pump();

          expect(winSvc.windowMinimized.value, isTrue);
          expect(winSvc.isWindowVisible, isFalse);
          expect(AmbientPulse.instance.isPaused, isTrue);
          final minimizedTicker = tester.widget<TickerMode>(
            find
                .descendant(
                  of: find.byType(DesktopShell),
                  matching: find.byType(TickerMode),
                )
                .first,
          );
          expect(minimizedTicker.enabled, isFalse);
          expect(
            TickerMode.valuesOf(
              tester.element(find.byType(DesktopHomeView)),
            ).enabled,
            isFalse,
          );

          // Restored and focused: tickers and ambient motion resume.
          await winSvc.debugHandleMethodCall(
            const MethodCall('onWindowStateChanged', {
              'maximized': false,
              'minimized': false,
              'focused': true,
            }),
          );
          await tester.pump();

          expect(winSvc.windowFocused.value, isTrue);
          expect(winSvc.isWindowVisible, isTrue);
          expect(winSvc.isWindowForeground, isTrue);
          expect(winSvc.shouldRunAmbientMotion, isTrue);
          expect(AmbientPulse.instance.isPaused, isFalse);
          final resumedTicker = tester.widget<TickerMode>(
            find
                .descendant(
                  of: find.byType(DesktopShell),
                  matching: find.byType(TickerMode),
                )
                .first,
          );
          expect(resumedTicker.enabled, isTrue);
          expect(
            TickerMode.valuesOf(
              tester.element(find.byType(DesktopHomeView)),
            ).enabled,
            isTrue,
          );

          // Hidden to tray: tickers mute until shown from tray.
          await winSvc.debugHandleMethodCall(
            const MethodCall('onHiddenToTray'),
          );
          await tester.pump();
          expect(winSvc.isWindowVisible, isFalse);
          expect(
            TickerMode.valuesOf(
              tester.element(find.byType(DesktopHomeView)),
            ).enabled,
            isFalse,
          );

          await winSvc.debugHandleMethodCall(
            const MethodCall('onTrayShow'),
          );
          await tester.pump();
          expect(winSvc.isWindowVisible, isTrue);
          expect(
            TickerMode.valuesOf(
              tester.element(find.byType(DesktopHomeView)),
            ).enabled,
            isTrue,
          );

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    testWidgets(
      'Desktop Marquee stays static with ellipsis when unhovered and scrolls only on pointer hover',
      (tester) async {
        final savedQuality = animQuality.value;
        addTearDown(() {
          animQuality.value = savedQuality;
          AmbientPulse.instance.applyQuality(savedQuality);
        });
        await setAnimQuality(AnimationQuality.smooth);
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        try {
          const longTitle =
              'Very Long Track Title That Overflows A Narrow Desktop Player Bar Width';

          await tester.pumpWidget(
            const MaterialApp(
              home: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: 140,
                    child: Marquee(
                      longTitle,
                      style: TextStyle(fontSize: 16),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          // Idle unhovered: static ellipsized Text, zero OverflowBox scroll loop.
          expect(find.byType(OverflowBox), findsNothing);
          final idleText = tester.widget<Text>(find.text(longTitle));
          expect(idleText.overflow, TextOverflow.ellipsis);

          // Hover starts desktop marquee loop.
          final gesture = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await gesture.addPointer(location: Offset.zero);
          addTearDown(gesture.removePointer);
          await gesture.moveTo(tester.getCenter(find.byType(Marquee)));
          await tester.pump();
          expect(find.byType(OverflowBox), findsOneWidget);

          await tester.pump(const Duration(milliseconds: 500));

          // Moving pointer away immediately stops and resets back to static Text.
          await gesture.moveTo(const Offset(5, 5));
          await tester.pump();
          expect(find.byType(OverflowBox), findsNothing);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    test(
      'desktopSkiaCacheBytesForQuality stays <= 20 MB across all quality modes for 512 MB iGPU headroom',
      () {
        for (final q in AnimationQuality.values) {
          expect(
            desktopSkiaCacheBytesForQuality(q),
            lessThanOrEqualTo(20 * 1024 * 1024),
          );
          expect(desktopSkiaCacheBytesForQuality(q), greaterThan(0));
        }
      },
    );

    testWidgets(
      'DesktopShellBackdrop paints ambient radial glow in color and pinned modes',
      (tester) async {
        final savedQuality = animQuality.value;
        final savedGrad = appGradient.value;
        addTearDown(() {
          animQuality.value = savedQuality;
          AmbientPulse.instance.applyQuality(savedQuality);
          appGradient.value = savedGrad;
          debugDefaultTargetPlatformOverride = null;
        });

        await setAnimQuality(AnimationQuality.smooth);
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;

        try {
          appGradient.value = const AppGradient(
            mode: 'color',
            color: Color(0xFFEDE3EF),
          );
          await tester.pumpWidget(
            MaterialApp(
              theme: polyTheme(resolveAccentColor('violet')),
              home: const DesktopShellBackdrop(
                artworkUrl: null,
                child: SizedBox.expand(),
              ),
            ),
          );
          await tester.pump();

          final glowPaintFinder = find.descendant(
            of: find.byType(DesktopShellBackdrop),
            matching: find.byWidgetPredicate(
              (w) =>
                  w is CustomPaint &&
                  w.painter != null &&
                  w.painter.runtimeType
                      .toString()
                      .contains('_SmoothEllipticalGlowPainter'),
            ),
          );
          expect(glowPaintFinder, findsOneWidget);

          appGradient.value = const AppGradient(
            mode: 'pinned',
            art: 'https://example.com/cover.jpg',
          );
          await tester.pump();
          expect(glowPaintFinder, findsOneWidget);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    test(
      'filterWaveTracks removes notInterested tracks and waveBans artists',
      () async {
        final savedBans = waveBans.value;
        addTearDown(() => waveBans.value = savedBans);

        fakeCore.settings['flutter_not_interested_v1'] = 'soundcloud:nope-1';
        waveBans.value = const [
          WaveBanEntry(ak: 'bannedartist', name: 'Banned Artist'),
        ];

        final tKeep = const Track(
          source: 'soundcloud',
          id: 'keep-1',
          title: 'Keep Track',
          artist: 'Good Artist',
          artwork: null,
          durationSec: 180,
          url: 'http://localhost/1',
        );
        final tNope = const Track(
          source: 'soundcloud',
          id: 'nope-1',
          title: 'Disliked',
          artist: 'Okay Artist',
          artwork: null,
          durationSec: 180,
          url: 'http://localhost/2',
        );
        final tBanned = const Track(
          source: 'youtube',
          id: 'ban-1',
          title: 'Banned Song',
          artist: 'Banned Artist feat. Guest',
          artwork: null,
          durationSec: 200,
          url: 'http://localhost/3',
        );

        final filtered = await filterWaveTracks([tKeep, tNope, tBanned]);
        expect(filtered.map((t) => t.id).toList(), ['keep-1']);
      },
    );

    testWidgets(
      'DesktopLibraryView grid rows never overlap titles/subtitles across boundary widths',
      (tester) async {
        fakeCore.playlistsOverride = [
          for (var i = 1; i <= 6; i++)
            PlaylistInfo(
              id: 'pl_grid_$i',
              name: 'Playlist RowTest $i',
              tracks: const [_FakeWave3Core._sampleTrack],
            ),
        ];
        addTearDown(() {
          fakeCore.playlistsOverride = null;
        });

        // Widths where SliverGridDelegateWithMaxCrossAxisExtent(210, spacing: 18)
        // previously disagreed with (availW / 210).ceil() and caused row 2 covers
        // to overlap row 1 titles & subtitles (e.g. 714px -> availW 670px).
        for (final width in const [714.0, 920.0, 1120.0]) {
          tester.view.physicalSize = Size(width, 900);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });

          final nav = DesktopNavController();
          await tester.pumpWidget(
            MaterialApp(
              theme: polyTheme(resolveAccentColor('violet')),
              home: DesktopNavScope(
                nav: nav,
                child: Scaffold(
                  body: DesktopLibraryView(nav: nav),
                ),
              ),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 500));

          expect(tester.takeException(), isNull, reason: 'No overflow at width=$width');

          // Verify the Grid uses FixedCrossAxisCount matching our exact tileH math,
          // and that EVERY row's title + subtitle sit strictly above the next row's cover.
          final sliverGrid = tester.widget<SliverGrid>(find.byType(SliverGrid));
          expect(
            sliverGrid.gridDelegate,
            isA<SliverGridDelegateWithFixedCrossAxisCount>(),
          );

          final allNames = const [
            'Faixas curtidas',
            'Playlist RowTest 1',
            'Playlist RowTest 2',
            'Playlist RowTest 3',
            'Playlist RowTest 4',
            'Playlist RowTest 5',
            'Playlist RowTest 6',
          ];
          final cardsByRow = <int, List<({Rect card, Rect title})>>{};
          for (final name in allNames) {
            final titleFinder = find.text(name);
            if (titleFinder.evaluate().isEmpty) continue;
            final cardFinder = find.ancestor(
              of: titleFinder,
              matching: find.byType(GestureDetector),
            );
            expect(cardFinder, findsAtLeastNWidgets(1));
            final cardRect = tester.getRect(cardFinder.first);
            final titleRect = tester.getRect(titleFinder);
            expect(
              titleRect.bottom + 14.0,
              lessThanOrEqualTo(cardRect.bottom + 1.0),
              reason: 'Title+subtitle must fit inside tile box for "$name" at width=$width',
            );
            final rowBucket = (cardRect.top / 10).round();
            cardsByRow.putIfAbsent(rowBucket, () => []).add((card: cardRect, title: titleRect));
          }
          final sortedRows = cardsByRow.keys.toList()..sort();
          expect(sortedRows.length, greaterThanOrEqualTo(2), reason: 'Need >=2 rows at width=$width');
          for (var r = 0; r < sortedRows.length - 1; r++) {
            final upper = cardsByRow[sortedRows[r]]!;
            final lower = cardsByRow[sortedRows[r + 1]]!;
            final maxUpperTitleBottom =
                upper.map((e) => e.title.bottom).reduce((a, b) => a > b ? a : b);
            final minLowerCardTop =
                lower.map((e) => e.card.top).reduce((a, b) => a < b ? a : b);
            expect(
              minLowerCardTop,
              greaterThan(maxUpperTitleBottom + 16.0),
              reason:
                  'Row ${r + 2} top ($minLowerCardTop) must stay strictly below Row ${r + 1} title bottom ($maxUpperTitleBottom) + subtitle at width=$width',
            );
          }

          nav.dispose();
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 200));
        }
      },
    );
  });
}
