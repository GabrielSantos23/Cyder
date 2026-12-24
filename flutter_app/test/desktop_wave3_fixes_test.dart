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
import 'package:waveform/api.dart';
import 'package:waveform/app_gradient.dart';
import 'package:waveform/art.dart' show desktopSkiaCacheBytesForQuality;
import 'package:waveform/audio.dart';
import 'package:waveform/auth_page.dart';
import 'package:waveform/desktop/desktop_fullscreen_player.dart';
import 'package:waveform/desktop/desktop_home_view.dart';
import 'package:waveform/desktop/desktop_library_view.dart';
import 'package:waveform/desktop/desktop_motion.dart';
import 'package:waveform/desktop/desktop_notifications_view.dart';
import 'package:waveform/desktop/desktop_player_bar.dart';
import 'package:waveform/desktop/desktop_profile_view.dart';
import 'package:waveform/desktop/desktop_settings_view.dart';
import 'package:waveform/desktop/desktop_shell.dart';
import 'package:waveform/desktop/desktop_side_panel.dart';
import 'package:waveform/desktop/desktop_theme_tokens.dart';
import 'package:waveform/desktop/win_platform_service.dart';
import 'package:waveform/feedback_sheet.dart';
import 'package:waveform/i18n.dart';
import 'package:waveform/import_page.dart';
import 'package:waveform/lyric_hit.dart'
    show
        LyricsData,
        clearLyricsMemoryCache,
        peekLyricsAlt,
        seedLyricsMemoryCache;
import 'package:waveform/main.dart' show PolyApp, audio;
import 'package:waveform/marquee.dart';
import 'package:waveform/profile_page.dart' show resetOwnProfileMemoryCache;
import 'package:waveform/smart_wave.dart';
import 'package:waveform/src/rust/api/core.dart';
import 'package:waveform/src/rust/api/library.dart';
import 'package:waveform/src/rust/frb_generated.dart';
import 'package:waveform/theme.dart';
import 'package:waveform/wave_sheet.dart' show StreakFireIcon;
import 'support/web_core.dart';
import 'package:waveform/ws_client.dart';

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
  RoomLink? room;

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
    Api.instance.account.value = null;
    appLang.value = 'pt';
    waveShowStreak.value = false;
    waveStreak.value = const WaveStreakState();
    waveMood.value = 0;
    waveCharacter.value = 0;
  });

  tearDown(() {
    Api.instance.account.value = null;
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

    testWidgets(
      'showDesktopFeedbackDialog under glassTheme renders opaque Dialog (a == 1.0) and dismisses on Esc',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: glassTheme(polyTheme(resolveAccentColor('violet'))),
              home: Scaffold(
                body: Builder(
                  builder: (ctx) => Center(
                    child: ElevatedButton(
                      onPressed: () => showDesktopFeedbackDialog(ctx),
                      child: const Text('Open Feedback'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          await tester.tap(find.text('Open Feedback'));
          await tester.pumpAndSettle();

          expect(find.byType(Dialog), findsOneWidget);
          expect(find.text('Feedback'), findsOneWidget);

          final dialog = tester.widget<Dialog>(find.byType(Dialog));
          expect(dialog.backgroundColor, isNotNull);
          expect(dialog.backgroundColor!.a, closeTo(1.0, 1e-6));

          final innerCs = Theme.of(
            tester.element(find.text('Feedback')),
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

    test('smoothAmbientTone clamps bright white and neon colors to eye-safe tones', () {
      for (final raw in const [
        Color(0xFFFFFFFF),
        Color(0xFFFFFF00),
        Color(0xFF00FF88),
        Color(0xFF000000),
      ]) {
        final safe = smoothAmbientTone(raw);
        final hsl = HSLColor.fromColor(safe);
        expect(hsl.lightness, lessThanOrEqualTo(0.34));
        expect(hsl.lightness, greaterThanOrEqualTo(0.14));
        expect(hsl.saturation, lessThanOrEqualTo(0.65));
      }
    });

    testWidgets(
      'Default off backdrop renders 100% opaque flat surfaces; DesktopPlayerView stays in .main with bar + collapsible left nav + hidden right side panel',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        appGradient.value = const AppGradient();
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        final List<FlutterErrorDetails> errors = [];
        final prevOnError = FlutterError.onError;
        FlutterError.onError = errors.add;
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: polyTheme(resolveAccentColor('violet')),
              home: const DesktopShell(),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));

          expect(DesktopTokens.isGlass(), isFalse);
          final ctx = tester.element(find.byType(DesktopHomeView));
          expect(DesktopTokens.navSurface(ctx).a, closeTo(1.0, 1e-6));
          expect(DesktopTokens.mainSurface(ctx).a, closeTo(1.0, 1e-6));
          expect(DesktopTokens.sideSurface(ctx).a, closeTo(1.0, 1e-6));
          expect(DesktopTokens.barSurface(ctx).a, closeTo(1.0, 1e-6));
          expect(DesktopTokens.cardSurface(ctx).a, closeTo(1.0, 1e-6));

          // Default search bar is visible in top bar on Home; SidebarToggleIcon is used.
          expect(find.byType(TextField), findsOneWidget);
          expect(find.byType(SidebarToggleIcon), findsWidgets);

          // Hide left sidebar via header button, then show again via top bar button.
          expect(find.byTooltip('Ocultar painel lateral'), findsOneWidget);
          expect(find.byTooltip('Mostrar painel lateral'), findsNothing);
          expect(find.byType(DesktopSidePanel), findsOneWidget);

          await tester.tap(find.byTooltip('Ocultar painel lateral'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 280));
          expect(find.byTooltip('Mostrar painel lateral'), findsOneWidget);

          await tester.tap(find.byTooltip('Mostrar painel lateral'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 280));
          expect(find.byTooltip('Ocultar painel lateral'), findsOneWidget);

          // Expand player: DesktopPlayerView opens in .main, bottom bar and top search bar hide,
          // right side panel auto-hides, left nav & top-bar side-panel toggle still work cleanly.
          await tester.tap(
            find.descendant(
              of: find.byType(DesktopPlayerBar),
              matching: find.byTooltip('Expandir'),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          expect(find.byType(DesktopPlayerView), findsOneWidget);
          expect(find.byType(DesktopPlayerBar), findsNothing);
          expect(find.byType(DesktopSidePanel), findsNothing);
          expect(find.byType(TextField), findsNothing);
          expect(find.byTooltip('Recolher'), findsOneWidget);

          // Toggling «Fila e letra» while expanded shows and hides side panel.
          await tester.tap(find.byTooltip('Painel da fila'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 280));
          expect(find.byType(DesktopSidePanel), findsOneWidget);

          await tester.tap(find.byTooltip('Painel da fila'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 280));
          expect(find.byType(DesktopSidePanel), findsNothing);

          // Left sidebar can still be toggled while DesktopPlayerView is open.
          await tester.tap(find.byTooltip('Ocultar painel lateral'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 280));
          expect(find.byTooltip('Mostrar painel lateral'), findsOneWidget);

          await tester.tap(find.byTooltip('Mostrar painel lateral'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 280));
          expect(find.byTooltip('Ocultar painel lateral'), findsOneWidget);

          // Pressing Esc exits expanded player EVEN when shell focus was cleared.
          FocusManager.instance.primaryFocus?.unfocus();
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          expect(find.byType(DesktopPlayerView), findsNothing);
          expect(find.byType(DesktopPlayerBar), findsOneWidget);
          expect(find.byType(DesktopSidePanel), findsOneWidget);
          expect(find.byType(TextField), findsOneWidget);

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
      'showDesktopFeedbackDialog & FeedbackSettingsCard adapt opaque colors across green/amber/pink themes',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        try {
          Future<({Color dialogBg, Color cardMid, Color botBtnBg})> measureTheme(
            String accentId,
          ) async {
            await tester.pumpWidget(
              MaterialApp(
                theme: glassTheme(polyTheme(resolveAccentColor(accentId))),
                home: Scaffold(
                  body: Builder(
                    builder: (ctx) => Center(
                      child: ElevatedButton(
                        onPressed: () => showDesktopFeedbackDialog(ctx),
                        child: const Text('Open Feedback Theme'),
                      ),
                    ),
                  ),
                ),
              ),
            );
            await tester.pump();
            await tester.tap(find.text('Open Feedback Theme'));
            await tester.pumpAndSettle();

            expect(find.text('Feedback'), findsOneWidget);
            expect(find.text('Escrever para @Poly_Music_UPD_bot'), findsOneWidget);

            final dialog = tester.widget<Dialog>(find.byType(Dialog));
            final innerCs = Theme.of(
              tester.element(find.text('Feedback')),
            ).colorScheme;
            expect(dialog.backgroundColor!.a, closeTo(1.0, 1e-6));
            expect(innerCs.surfaceContainer.a, closeTo(1.0, 1e-6));
            expect(innerCs.surfaceContainerHigh.a, closeTo(1.0, 1e-6));

            // Ensure no container inside feedback dialog uses hardcoded #2AABEE.
            for (final w in tester.widgetList<Container>(
              find.descendant(
                of: find.byType(Dialog),
                matching: find.byType(Container),
              ),
            )) {
              final dec = w.decoration;
              if (dec is BoxDecoration) {
                expect(dec.color, isNot(const Color(0xFF2AABEE)));
                expect(
                  dec.border?.top.color,
                  isNot(const Color(0xFF2AABEE).withValues(alpha: 0.28)),
                );
              }
            }

            final botBtn = tester.widget<FilledButton>(
              find.ancestor(
                of: find.text('Escrever para @Poly_Music_UPD_bot'),
                matching: find.byType(FilledButton),
              ),
            );
            final botBtnBg =
                botBtn.style?.backgroundColor?.resolve(<WidgetState>{}) ??
                innerCs.primary;

            final result = (
              dialogBg: dialog.backgroundColor!,
              cardMid: innerCs.surfaceContainer,
              botBtnBg: botBtnBg,
            );

            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
            await tester.pumpAndSettle();
            expect(find.byType(Dialog), findsNothing);
            return result;
          }

          final green = await measureTheme('green');
          final amber = await measureTheme('amber');
          final pink = await measureTheme('pink');

          expect(green.dialogBg, isNot(amber.dialogBg));
          expect(amber.dialogBg, isNot(pink.dialogBg));
          expect(green.cardMid, isNot(amber.cardMid));
          expect(green.botBtnBg, isNot(amber.botBtnBg));

          // Verify FeedbackSettingsCard inside DesktopNavScope opens Dialog.
          final nav = DesktopNavController();
          addTearDown(nav.dispose);
          await tester.pumpWidget(
            MaterialApp(
              theme: glassTheme(polyTheme(resolveAccentColor('green'))),
              home: DesktopNavScope(
                nav: nav,
                child: Scaffold(
                  body: ListView(
                    children: const [FeedbackSettingsCard()],
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Relatar um bug'));
          await tester.pumpAndSettle();

          expect(find.byType(Dialog), findsOneWidget);
          expect(find.text('Feedback'), findsOneWidget);

          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(seconds: 3));
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    testWidgets(
      'showDesktopTogetherDialog adapts opaque surfaces & polished lobby cards across green/amber themes',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        try {
          Future<({Color dialogBg, Color primary})> measureLobby(
            String accentId,
          ) async {
            await tester.pumpWidget(
              MaterialApp(
                theme: glassTheme(polyTheme(resolveAccentColor(accentId))),
                home: Scaffold(
                  body: Builder(
                    builder: (ctx) => Center(
                      child: ElevatedButton(
                        onPressed: () => showDesktopTogetherDialog(ctx),
                        child: const Text('Open Together'),
                      ),
                    ),
                  ),
                ),
              ),
            );
            await tester.pump();
            await tester.tap(find.text('Open Together'));
            await tester.pumpAndSettle();

            expect(find.byType(Dialog), findsOneWidget);
            expect(find.text('Ouvir junto'), findsOneWidget);
            expect(find.text('Sincronizado ao segundo'), findsOneWidget);
            expect(find.text('Fila compartilhada'), findsOneWidget);
            expect(find.text('Chat ao vivo'), findsOneWidget);
            expect(find.text('Criar sala'), findsOneWidget);

            final dialog = tester.widget<Dialog>(find.byType(Dialog));
            final innerCs = Theme.of(
              tester.element(find.text('Ouvir junto')),
            ).colorScheme;
            expect(dialog.backgroundColor!.a, closeTo(1.0, 1e-6));
            expect(innerCs.surfaceContainer.a, closeTo(1.0, 1e-6));
            expect(innerCs.surfaceContainerHigh.a, closeTo(1.0, 1e-6));

            final result = (
              dialogBg: dialog.backgroundColor!,
              primary: innerCs.primary,
            );

            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
            await tester.pumpAndSettle();
            expect(find.byType(Dialog), findsNothing);
            return result;
          }

          final green = await measureLobby('green');
          final amber = await measureLobby('amber');
          expect(green.dialogBg, isNot(amber.dialogBg));
          expect(green.primary, isNot(amber.primary));

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(seconds: 3));
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    testWidgets(
      'custom accent #004dff preserves exact blue primary in polyTheme and DesktopSettingsView uses circular palette wheel',
      (tester) async {
        final defaultTheme = polyTheme();
        expect(defaultTheme.colorScheme.primary, isNot(const Color(0xFF004DFF)));

        final blueTheme = polyTheme(const Color(0xFF004DFF));
        expect(blueTheme.colorScheme.primary, const Color(0xFF004DFF));
        expect(blueTheme.colorScheme.onPrimary, Colors.white);

        final savedAccent = themeAccent.value;
        themeAccent.value = 'violet';
        addTearDown(() => themeAccent.value = savedAccent);

        final nav = DesktopNavController();
        addTearDown(nav.dispose);

        tester.view.physicalSize = const Size(1280, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: polyTheme(resolveAccentColor('violet')),
              home: Scaffold(body: DesktopSettingsView(nav: nav)),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.byIcon(Icons.palette_rounded), findsWidgets);
          final customBtn = find.byTooltip('Cor personalizada');
          expect(customBtn, findsOneWidget);
          await tester.tap(customBtn);
          await tester.pumpAndSettle();

          expect(find.text('Cor de destaque personalizada'), findsOneWidget);
          expect(find.text('Matiz'), findsNothing);
          expect(find.text('Saturação'), findsNothing);
          expect(find.text('Brilho'), findsNothing);
          expect(find.byType(Slider), findsNothing);

          await tester.enterText(
            find.descendant(
              of: find.byType(Dialog),
              matching: find.byType(TextField),
            ),
            '004dff',
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Aplicar'));
          await tester.pumpAndSettle();

          expect(themeAccent.value, '#004dff');
          final applied = polyTheme(resolveAccentColor(themeAccent.value));
          expect(applied.colorScheme.primary, const Color(0xFF004DFF));

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(seconds: 3));
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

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

    testWidgets(
      'AnimationQuality defaults to smooth, switches smoothly in DesktopSettingsView, throttles AmbientPulse, and disables MediaQuery animations when off',
      (tester) async {
        final savedQuality = animQuality.value;
        addTearDown(() {
          animQuality.value = savedQuality;
          AmbientPulse.instance.applyQuality(savedQuality);
        });

        expect(parseAnimQuality(null), AnimationQuality.smooth);
        expect(parseAnimQuality('reduced'), AnimationQuality.reduced);
        expect(parseAnimQuality('off'), AnimationQuality.off);

        await setAnimQuality(AnimationQuality.smooth);
        expect(animQuality.value, AnimationQuality.smooth);
        expect(AmbientPulse.instance.forceDisabled, isFalse);
        expect(AmbientPulse.instance.usesVsync, isTrue);
        expect(AmbientPulse.instance.currentActivePeriod, Duration.zero);
        expect(AmbientPulse.instance.currentIdlePeriod, Duration.zero);

        final nav = DesktopNavController();
        addTearDown(nav.dispose);

        tester.view.physicalSize = const Size(1280, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: polyTheme(resolveAccentColor('violet')),
              home: Scaffold(body: DesktopSettingsView(nav: nav)),
            ),
          );
          await tester.pumpAndSettle();

          final animRow = find.text('Animações e fluidez');
          await tester.ensureVisible(animRow);
          expect(animRow, findsOneWidget);
          expect(find.text('Fluido'), findsOneWidget);
          expect(find.text('Econômico'), findsOneWidget);
          expect(find.text('Desl.'), findsWidgets);

          await tester.tap(find.text('Econômico'));
          await tester.pumpAndSettle();
          expect(animQuality.value, AnimationQuality.reduced);
          expect(fakeCore.settings[animQualitySettingKey], 'reduced');
          expect(AmbientPulse.instance.forceDisabled, isFalse);
          expect(AmbientPulse.instance.usesVsync, isFalse);
          expect(
            AmbientPulse.instance.currentActivePeriod,
            const Duration(milliseconds: 85),
          );

          await tester.tap(find.text('Desl.').last);
          await tester.pumpAndSettle();
          expect(animQuality.value, AnimationQuality.off);
          expect(fakeCore.settings[animQualitySettingKey], 'off');
          expect(AmbientPulse.instance.forceDisabled, isTrue);

          // Verify PolyApp propagates disableAnimations into descendant MediaQuery when off.
          await tester.pumpWidget(const PolyApp());
          await tester.pump();
          expect(find.byType(AuthPage), findsNothing);
          expect(find.byType(DesktopShell), findsOneWidget);
          expect(
            MediaQuery.disableAnimationsOf(
              tester.element(find.byType(DesktopShell)),
            ),
            isTrue,
          );

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(seconds: 3));
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    testWidgets(
      'Minimalist DesktopPlayerView centers pod when lyrics are absent and shows 2-column stage lyrics without A SEGUIR when lyrics exist',
      (tester) async {
        const noLyricsTrack = Track(
          source: 'soundcloud',
          id: 'no-lyr-1',
          title: 'Silent Instrumentals',
          artist: 'Poly Synth',
          artwork: null,
          durationSec: 195.0,
          url: 'http://127.0.0.1:0/no-lyr-1',
        );

        final nav = DesktopNavController();
        addTearDown(nav.dispose);

        tester.view.physicalSize = const Size(1280, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        try {
          // 1) Track WITHOUT lyrics -> centered cover + scrubber + transport pod, no lyrics column.
          seedLyricsMemoryCache(noLyricsTrack, null);
          final noLyricsHandler = _TestPlayerAudioHandler(noLyricsTrack);
          audio = noLyricsHandler;

          await tester.pumpWidget(
            MaterialApp(
              theme: polyTheme(resolveAccentColor('violet')),
              home: Scaffold(body: DesktopPlayerView(nav: nav)),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));

          expect(find.byType(DesktopLyricsView), findsNothing);
          expect(find.text('Letra não encontrada para esta música'), findsNothing);
          expect(find.text('Silent Instrumentals'), findsOneWidget);
          expect(find.byTooltip('Aleatório'), findsOneWidget);
          expect(find.byTooltip('Pausar'), findsOneWidget);
          // Pause button sits horizontally centered in the 1280px viewport.
          final centeredPauseX = tester.getCenter(find.byTooltip('Pausar')).dx;
          expect(centeredPauseX, closeTo(640.0, 2.0));

          // 2) Track WITH synced lyrics -> 2-column layout with DesktopLyricsView stage on the right.
          seedLyricsMemoryCache(_FakeWave3Core._sampleTrack, (
            const LyricsData(
              plain: 'Neon sky above the road\nKeep the engine running slow',
              synced: [
                LyricLine(timeSec: 5.0, text: 'Neon sky above the road'),
                LyricLine(timeSec: 12.0, text: 'Keep the engine running slow'),
              ],
              provider: 'lrclib',
            ),
            'LRCLIB',
          ));
          final withLyricsHandler =
              _TestPlayerAudioHandler(_FakeWave3Core._sampleTrack);
          audio = withLyricsHandler;

          await tester.pumpWidget(
            MaterialApp(
              key: const ValueKey('with-lyrics-player'),
              theme: polyTheme(resolveAccentColor('violet')),
              home: Scaffold(body: DesktopPlayerView(nav: nav)),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));

          // A SEGUIR queue card is completely removed from DesktopPlayerView.
          expect(find.text('A SEGUIR'), findsNothing);
          expect(find.text('Avançar'), findsNothing);
          expect(find.textContaining('Fila completa'), findsNothing);

          // Track header & scrubber info rendered in left pod.
          expect(find.text('Midnight Signal'), findsOneWidget);
          expect(find.text('Poly Synth'), findsOneWidget);
          expect(find.text('0:42'), findsOneWidget);
          expect(find.text('3:15'), findsOneWidget);
          expect(find.text('0:59'), findsOneWidget);

          // Off-cover transport controls are directly visible without hovering the cover,
          // shifted to the left column when lyrics appear on the right.
          expect(find.byTooltip('Aleatório'), findsOneWidget);
          expect(find.byTooltip('Anterior'), findsOneWidget);
          expect(find.byTooltip('Pausar'), findsOneWidget);
          expect(find.byTooltip('Próximo'), findsOneWidget);
          expect(find.byTooltip('Repetir'), findsOneWidget);
          expect(
            tester.getCenter(find.byTooltip('Pausar')).dx,
            lessThan(560.0),
          );

          // Lyrics view renders in open borderless stage mode WITHOUT floating pill/offset toolbar.
          final lyrFinder = find.byType(DesktopLyricsView);
          expect(lyrFinder, findsOneWidget);
          final lyrWidget = tester.widget<DesktopLyricsView>(lyrFinder);
          expect(lyrWidget.stage, isTrue);
          expect(find.text('Neon sky above the road'), findsOneWidget);
          expect(find.text('LRCLIB'), findsNothing);
          expect(find.text('−0,5 s'), findsNothing);
          expect(find.text('+0,5 s'), findsNothing);
          expect(find.byTooltip('Outra letra'), findsNothing);

          // ⋯ menu contains «Trocar provedor da letra» with current provider badge and cycles alt.
          expect(peekLyricsAlt(_FakeWave3Core._sampleTrack), 0);
          await tester.tap(find.byTooltip('Mais'));
          await tester.pumpAndSettle();
          expect(find.text('Trocar provedor da letra'), findsOneWidget);
          expect(find.text('LRCLIB'), findsOneWidget);
          await tester.tap(find.text('Trocar provedor da letra'));
          await tester.pumpAndSettle();
          expect(peekLyricsAlt(_FakeWave3Core._sampleTrack), 1);

          // Tapping Pause toggles playing state cleanly off-cover.
          await tester.tap(find.byTooltip('Pausar'));
          await tester.pump(const Duration(milliseconds: 150));
          expect(withLyricsHandler.player.playing, isFalse);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(seconds: 3));
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    testWidgets(
      'DesktopPlayerView transport buttons stay 100% hit-testable (top, center, bottom) across wide resolutions without lyrics (Ticket #6)',
      (tester) async {
        const noLyricsTrack = Track(
          source: 'soundcloud',
          id: 'ticket-6-track',
          title: 'Transa - Supernova',
          artist: 'JGMZ',
          artwork: null,
          durationSec: 211.0,
          url: 'http://127.0.0.1:0/ticket-6',
        );

        seedLyricsMemoryCache(noLyricsTrack, null);
        addTearDown(tester.view.reset);

        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        try {
        // Exact Ticket #6 sizes: 1040x780 (1280x820 window minus sidebar),
        // 900x720 (narrow wide-mode), 1280x820, and 1920x1080.
        for (final size in const [
          Size(1040, 780),
          Size(900, 720),
          Size(1280, 820),
          Size(1920, 1080),
        ]) {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;

          final nav = DesktopNavController();
          final handler = _TestPlayerAudioHandler(noLyricsTrack);
          audio = handler;

          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey('t6_${size.width}x${size.height}'),
              theme: polyTheme(resolveAccentColor('violet')),
              home: Scaffold(body: DesktopPlayerView(nav: nav)),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 260));

          // Tap Próximo at top, center, and bottom of its rendered box.
          final nextRect = tester.getRect(find.byTooltip('Próximo'));
          for (final pt in [
            Offset(nextRect.center.dx, nextRect.top + 4),
            nextRect.center,
            Offset(nextRect.center.dx, nextRect.bottom - 4),
          ]) {
            final before = handler.nextCalls;
            await tester.tapAt(pt);
            await tester.pump();
            expect(
              handler.nextCalls,
              before + 1,
              reason: 'Próximo missed tap at $pt in viewport $size',
            );
          }

          // Tap Anterior at center and bottom edge.
          final prevRect = tester.getRect(find.byTooltip('Anterior'));
          for (final pt in [
            prevRect.center,
            Offset(prevRect.center.dx, prevRect.bottom - 4),
          ]) {
            final before = handler.prevCalls;
            await tester.tapAt(pt);
            await tester.pump();
            expect(
              handler.prevCalls,
              before + 1,
              reason: 'Anterior missed tap at $pt in viewport $size',
            );
          }

          // Tap Pausar/Tocar at bottom edge.
          final playRect = tester.getRect(find.byTooltip('Pausar'));
          final wasPlaying = handler.player.playing;
          await tester.tapAt(Offset(playRect.center.dx, playRect.bottom - 4));
          await tester.pump(const Duration(milliseconds: 50));
          expect(
            handler.player.playing,
            !wasPlaying,
            reason: 'Play/Pause missed bottom-edge tap in viewport $size',
          );

          // Tap Aleatório at bottom edge.
          final shufRect = tester.getRect(find.byTooltip('Aleatório'));
          final wasShuf = handler.shuffleOn.value;
          await tester.tapAt(Offset(shufRect.center.dx, shufRect.bottom - 4));
          await tester.pump();
          expect(
            handler.shuffleOn.value,
            !wasShuf,
            reason: 'Shuffle missed bottom-edge tap in viewport $size',
          );

          // Tap Repetir at bottom edge.
          final repRect = tester.getRect(find.byTooltip('Repetir'));
          final prevLoop = handler.player.loopMode;
          await tester.tapAt(Offset(repRect.center.dx, repRect.bottom - 4));
          await tester.pump();
          expect(
            handler.player.loopMode,
            isNot(prevLoop),
            reason: 'Repeat missed bottom-edge tap in viewport $size',
          );

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          nav.dispose();
        }
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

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
      'Left sidebar switches tabs on first multi-frame human click, and Settings «Painel lateral» toggle hides/restores right panel summon buttons',
      (tester) async {
        final savedQuality = animQuality.value;
        addTearDown(() {
          animQuality.value = savedQuality;
          AmbientPulse.instance.applyQuality(savedQuality);
        });
        await setAnimQuality(AnimationQuality.smooth);

        tester.view.physicalSize = const Size(1280, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        appGradient.value = const AppGradient();
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        final List<FlutterErrorDetails> errors = [];
        final prevOnError = FlutterError.onError;
        FlutterError.onError = errors.add;
        try {
          Future<void> humanClick(Finder target) async {
            final g = await tester.startGesture(tester.getCenter(target));
            for (var i = 0; i < 6; i++) {
              await tester.pump(const Duration(milliseconds: 10));
            }
            await g.up();
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 250));
          }

          await tester.pumpWidget(
            MaterialApp(
              theme: polyTheme(resolveAccentColor('violet')),
              home: const DesktopShell(),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));

          DesktopNavTab currentTab() =>
              DesktopNavScope.peek(tester.element(find.byKey(const ValueKey('desktop_library_list'))))!.tab;

          // Multi-frame press-hold-release clicks on left sidebar register on first click.
          expect(currentTab(), DesktopNavTab.home);
          await humanClick(find.byTooltip('Busca').first);
          expect(currentTab(), DesktopNavTab.search);

          await humanClick(find.byTooltip('Biblioteca').first);
          expect(currentTab(), DesktopNavTab.library);

          await humanClick(find.byTooltip('Configurações').first);
          expect(currentTab(), DesktopNavTab.settings);

          await humanClick(find.byTooltip('Início').first);
          expect(currentTab(), DesktopNavTab.home);

          // Initially right panel and all summon buttons are present.
          expect(find.byType(DesktopSidePanel), findsOneWidget);
          expect(find.byTooltip('Painel da fila'), findsOneWidget);
          expect(find.byTooltip('Letra da música'), findsOneWidget);
          expect(find.byTooltip('Fila'), findsOneWidget);

          // Collapsing via header summon button hides panel but keeps summon button visible.
          await tester.tap(find.byTooltip('Painel da fila'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 280));
          expect(find.byType(DesktopSidePanel), findsNothing);
          expect(find.byTooltip('Painel da fila'), findsOneWidget);

          await tester.tap(find.byTooltip('Painel da fila'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 280));
          expect(find.byType(DesktopSidePanel), findsOneWidget);

          // Turning OFF «Painel lateral» in Settings hides panel AND all right-panel summon buttons.
          await humanClick(find.byTooltip('Configurações').first);
          await tester.pumpAndSettle();
          final sideTitleFinder = find.text('Painel lateral');
          await tester.ensureVisible(sideTitleFinder);
          await tester.pumpAndSettle();
          final sideRowFinder = find
              .ancestor(of: sideTitleFinder, matching: find.byType(Row))
              .first;
          final sideSwitchFinder = find.descendant(
            of: sideRowFinder,
            matching: find.byType(GestureDetector),
          );

          await tester.tap(sideSwitchFinder);
          await tester.pumpAndSettle();

          expect(find.byType(DesktopSidePanel), findsNothing);
          expect(find.byTooltip('Painel da fila'), findsNothing);
          expect(find.byTooltip('Letra da música'), findsNothing);
          expect(find.byTooltip('Fila'), findsNothing);
          expect(fakeCore.settings['ui_desktop_right_side_enabled'], '0');

          // Summon button stays hidden after navigating to Início.
          await humanClick(find.byTooltip('Início').first);
          expect(find.byType(DesktopSidePanel), findsNothing);
          expect(find.byTooltip('Painel da fila'), findsNothing);

          // Turning «Painel lateral» back ON restores panel AND summon buttons.
          await humanClick(find.byTooltip('Configurações').first);
          await tester.pumpAndSettle();
          await tester.ensureVisible(sideTitleFinder);
          await tester.pumpAndSettle();
          await tester.tap(sideSwitchFinder);
          await tester.pumpAndSettle();

          expect(find.byType(DesktopSidePanel), findsOneWidget);
          expect(find.byTooltip('Painel da fila'), findsOneWidget);
          expect(find.byTooltip('Letra da música'), findsOneWidget);
          expect(find.byTooltip('Fila'), findsOneWidget);
          expect(fakeCore.settings['ui_desktop_right_side_enabled'], '1');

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

        await notInterested(source: 'soundcloud', id: 'nope-1');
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

    test(
      'WsClient.notifyForegroundActivity is safe when signed out and reset profile caches cleanly',
      () {
        expect(Api.instance.signedIn, isFalse);
        WsClient.instance.notifyForegroundActivity();
        expect(WsClient.instance.isConnected, isFalse);

        resetOwnProfileMemoryCache();
        resetDesktopProfileMemoryCache();
      },
    );

    testWidgets(
      'DesktopNotificationsView handles signed-out state and live WS notificationsVersion updates',
      (tester) async {
        final nav = DesktopNavController();
        addTearDown(nav.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: polyTheme(resolveAccentColor('violet')),
            home: DesktopNavScope(
              nav: nav,
              child: const Scaffold(
                body: DesktopNotificationsView(),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        expect(find.byType(DesktopNotificationsView), findsOneWidget);

        // Bumping notificationsVersion while mounted schedules a clean reload without throwing.
        WsClient.instance.notificationsVersion.value++;
        await tester.pump();

        // Verify DesktopNavScope is reachable and routes shared playlists inline.
        nav.openSharedPlaylistView('plcode42');
        expect(nav.tab, DesktopNavTab.sharedPlaylist);
        expect(nav.activeSharedCode, 'plcode42');

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 1));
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
          resetDesktopLibraryMemoryCache();
        });
        resetDesktopLibraryMemoryCache();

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
              matching: find.byType(InkWell),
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
