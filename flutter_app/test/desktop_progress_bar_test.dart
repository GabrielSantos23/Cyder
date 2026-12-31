import 'dart:async';
import 'dart:typed_data';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart' show LoopMode, ProcessingState;
import 'package:waveform/anim_settings.dart';
import 'package:waveform/app_gradient.dart' show AppGradient, appGradient;
import 'package:waveform/audio.dart' show PolyAudioHandler, PolyPlayerView, ShuffleMode;
import 'package:waveform/desktop/desktop_player_bar.dart';
import 'package:waveform/desktop/desktop_progress_bar.dart';
import 'package:waveform/desktop/desktop_theme_tokens.dart';
import 'package:waveform/desktop/win_platform_service.dart';
import 'package:waveform/main.dart' show audio;
import 'package:waveform/src/rust/api/core.dart' show Track;
import 'package:waveform/theme.dart' show polyTheme, resolveAccentColor;

class _FakePlayerView implements PolyPlayerView {
  _FakePlayerView({
    required this.playing,
    required this.position,
    required this.duration,
  });

  final StreamController<bool> _playingCtrl =
      StreamController<bool>.broadcast();
  final StreamController<Duration> _posCtrl =
      StreamController<Duration>.broadcast();
  final StreamController<Duration?> _durCtrl =
      StreamController<Duration?>.broadcast();
  final StreamController<LoopMode> _loopCtrl =
      StreamController<LoopMode>.broadcast();

  @override
  bool playing;

  @override
  Duration position;

  @override
  Duration? duration;

  @override
  Stream<bool> get playingStream => _playingCtrl.stream;

  @override
  Stream<Duration> get positionStream => _posCtrl.stream;

  @override
  Stream<Duration?> get durationStream => _durCtrl.stream;

  @override
  LoopMode get loopMode => LoopMode.off;

  @override
  Stream<LoopMode> get loopModeStream => _loopCtrl.stream;

  @override
  int? get currentIndex => 0;

  @override
  Stream<int?> get currentIndexStream => const Stream<int?>.empty();

  @override
  double get speed => 1.0;

  @override
  ProcessingState get processingState => ProcessingState.ready;

  @override
  Duration get bufferedPosition => position;

  @override
  bool get hasNext => false;

  @override
  bool get hasPrevious => false;

  void setPosition(Duration next) {
    position = next;
    _posCtrl.add(next);
  }

  void setPlaying(bool next) {
    playing = next;
    _playingCtrl.add(next);
  }

  void dispose() {
    _playingCtrl.close();
    _posCtrl.close();
    _durCtrl.close();
    _loopCtrl.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeAudioHandler extends BaseAudioHandler implements PolyAudioHandler {
  @override
  final ValueNotifier<ShuffleMode> shuffleShown = ValueNotifier(ShuffleMode.off);
  @override
  bool isSuggested(Track t) => false;
  @override
  Track? remoteTrack;
  _FakeAudioHandler({Track? initialTrack, Duration? pos, Duration? dur})
    : _current = initialTrack,
      player = _FakePlayerView(
        playing: false,
        position: pos ?? Duration.zero,
        duration: dur,
      ) {
    if (initialTrack != null) {
      mediaItem.add(
        MediaItem(
          id: initialTrack.url,
          title: initialTrack.title,
          artist: initialTrack.artist,
          artUri: initialTrack.artwork == null
              ? null
              : Uri.tryParse(initialTrack.artwork!),
          duration: dur,
        ),
      );
      playbackState.add(
        PlaybackState(
          playing: false,
          processingState: AudioProcessingState.ready,
          queueIndex: 0,
        ),
      );
    } else {
      mediaItem.add(null);
      playbackState.add(PlaybackState());
    }
  }

  final Track? _current;
  final List<Duration> seeks = <Duration>[];

  @override
  final _FakePlayerView player;

  @override
  final ValueNotifier<bool> shuffleOn = ValueNotifier<bool>(false);

  @override
  final ValueNotifier<double> masterVolume = ValueNotifier<double>(1.0);

  @override
  final ValueNotifier<bool> muted = ValueNotifier<bool>(false);

  @override
  Track? get current => _current;

  @override
  List<Track> get tracks => _current == null ? const [] : <Track>[_current];

  @override
  DateTime? get sleepAt => null;

  @override
  int? get sleepAfterTracks => null;

  @override
  bool loopOn(Track t) => false;

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
    player.setPosition(position);
  }

  void setPlaying(bool v) {
    player.setPlaying(v);
    playbackState.add(
      PlaybackState(
        playing: v,
        processingState: AudioProcessingState.ready,
        queueIndex: 0,
      ),
    );
  }

  void dispose() {
    player.dispose();
    mediaItem.close();
    playbackState.close();
    shuffleOn.dispose();
    masterVolume.dispose();
    muted.dispose();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Track _sampleTrack({String? artwork}) => Track(
  source: 'soundcloud',
  id: 'yandex_bar_1',
  title: 'Night Drive',
  artist: 'Poly Synth',
  artwork: artwork,
  durationSec: 200.0,
  url: 'https://example.com/track/1',
);

void main() {
  tearDown(() {
    progressBarCompanion.value = ProgressBarCompanion.none;
    animQuality.value = AnimationQuality.smooth;
    appGradient.value = const AppGradient();
    externalProgressAudioEnergySampler = null;
    clearAdaptiveBarColorCacheForTest();
  });

  group('Adaptive cover HSL & audio energy unit tests', () {
    test('computeAdaptiveBarColorFromColor locks HSL lightness to dark 11.5%', () {
      for (final raw in const <Color>[
        Color(0xFFFF3344),
        Color(0xFF00E5FF),
        Color(0xFFFED42B),
        Color(0xFF4CAF50),
        Color(0xFF9B84EC),
      ]) {
        final adapted = computeAdaptiveBarColorFromColor(raw);
        final rawHsl = HSLColor.fromColor(raw);
        final outHsl = HSLColor.fromColor(adapted);
        expect(outHsl.lightness, closeTo(adaptiveBarTargetLightness, 0.012));
        expect(outHsl.hue, closeTo(rawHsl.hue, 3.0));
        expect(outHsl.saturation, lessThanOrEqualTo(0.58));
      }
    });

    test('computeAdaptiveBarColorFromRgba extracts chromatic dominant at deep dark L', () {
      // 4x4 bright cyan RGBA image
      final rgba = Uint8List(4 * 4 * 4);
      for (var i = 0; i < 16; i++) {
        rgba[i * 4] = 40;
        rgba[i * 4 + 1] = 200;
        rgba[i * 4 + 2] = 250;
        rgba[i * 4 + 3] = 255;
      }
      final color = computeAdaptiveBarColorFromRgba(rgba, 4, 4);
      expect(color, isNotNull);
      final hsl = HSLColor.fromColor(color!);
      expect(hsl.lightness, closeTo(adaptiveBarTargetLightness, 0.012));
      expect(hsl.hue, inInclusiveRange(180.0, 210.0));
    });

    test('parseProgressBarCompanion round-trips all companion skins', () {
      expect(parseProgressBarCompanion(null), ProgressBarCompanion.none);
      expect(parseProgressBarCompanion('none'), ProgressBarCompanion.none);
      expect(parseProgressBarCompanion('car'), ProgressBarCompanion.car);
      expect(parseProgressBarCompanion('duck'), ProgressBarCompanion.duck);
      expect(parseProgressBarCompanion('nyan'), ProgressBarCompanion.nyan);
      expect(parseProgressBarCompanion('cosmic'), ProgressBarCompanion.cosmic);
    });

    test('sampleProgressAudioEnergy is zero on pause and bounded while playing', () {
      final paused = sampleProgressAudioEnergy(playing: false, timeSec: 2.5);
      expect(paused.bass, 0.0);
      expect(paused.energy, 0.0);

      for (var t = 0.0; t < 4.0; t += 0.13) {
        final active = sampleProgressAudioEnergy(playing: true, timeSec: t);
        expect(active.bass, inInclusiveRange(0.0, 1.0));
        expect(active.energy, inInclusiveRange(0.0, 1.0));
      }
    });
  });

  group('DesktopPlayerBar compact translucent bar', () {
    testWidgets(
      '72px translucent surface tinted by the cover, theme surface without one',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        final fake = _FakeAudioHandler(initialTrack: null);
        audio = fake;
        final nav = DesktopNavController();
        addTearDown(() {
          nav.dispose();
          fake.dispose();
          debugDefaultTargetPlatformOverride = null;
        });

        try {
          tester.view.physicalSize = const Size(1000, 200);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          // 1. Dark theme with no track -> theme surface
          await tester.pumpWidget(
            MaterialApp(
              theme: polyTheme(resolveAccentColor('violet')),
              home: Scaffold(
                body: Align(
                  alignment: Alignment.bottomCenter,
                  child: DesktopPlayerBar(
                    nav: nav,
                    topHeadroom: DesktopPlayerBar.defaultTopHeadroom,
                    bottomHeadroom: DesktopPlayerBar.defaultBottomHeadroom,
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          final containerFinder = find.byKey(
            const ValueKey('desktop_player_bar_container'),
          );
          expect(containerFinder, findsOneWidget);
          expect(tester.getSize(containerFinder).height, 72.0);

          final darkBox = tester.widget<AnimatedContainer>(containerFinder);
          final darkDec = darkBox.decoration! as BoxDecoration;
          expect(darkDec.color!.a, closeTo(0.72, 0.01));
          expect(find.byType(BackdropFilter), findsOneWidget);
          expect(darkDec.borderRadius, BorderRadius.circular(12.0));

          // Top scrubber uses adaptive app accent color (not hardcoded yellow)
          final topPainter =
              tester
                      .widget<CustomPaint>(
                        find.byKey(const ValueKey('desktop_top_progress_paint')),
                      )
                      .painter!
                  as DesktopTopProgressPainter;
          expect(
            topPainter.accentColor,
            polyTheme(resolveAccentColor('violet')).colorScheme.primary,
          );

          // 2. Light theme with no track -> light theme surface
          await tester.pumpWidget(
            MaterialApp(
              key: const ValueKey('light_theme_app'),
              theme: ThemeData.light(useMaterial3: true),
              home: Scaffold(
                body: Align(
                  alignment: Alignment.bottomCenter,
                  child: DesktopPlayerBar(nav: nav),
                ),
              ),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          final lightBox = tester.widget<AnimatedContainer>(containerFinder);
          expect(
            (lightBox.decoration! as BoxDecoration).color,
            const Color(0xFFECEAE3).withValues(alpha: 0.72),
          );

          // 3. Track with cached cover color: the bar takes its hue
          const artUrl = 'https://example.com/vivid-cover.jpg';
          seedAdaptiveBarColorForTest(artUrl, const Color(0xFFFF3050));
          final fakeWithTrack = _FakeAudioHandler(
            initialTrack: _sampleTrack(artwork: artUrl),
            pos: const Duration(seconds: 50),
            dur: const Duration(seconds: 200),
          );
          audio = fakeWithTrack;
          addTearDown(fakeWithTrack.dispose);

          await tester.pumpWidget(
            MaterialApp(
              key: const ValueKey('track_theme_app'),
              theme: polyTheme(resolveAccentColor('violet')),
              home: Scaffold(
                body: Align(
                  alignment: Alignment.bottomCenter,
                  child: DesktopPlayerBar(nav: nav),
                ),
              ),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));

          final trackColor =
              (tester.widget<AnimatedContainer>(containerFinder).decoration!
                      as BoxDecoration)
                  .color!;
          final hsl = HSLColor.fromColor(trackColor.withValues(alpha: 1.0));
          expect(trackColor.a, closeTo(0.72, 0.01));
          expect(hsl.lightness, closeTo(0.19, 0.01));
          expect(
            hsl.hue,
            closeTo(HSLColor.fromColor(peekAdaptiveBarColor(artUrl)!).hue, 3),
          );

          // Vivid color backdrop visibly tints menuSurface (opaque) & barSurface (glass)
          appGradient.value = const AppGradient(
            mode: 'color',
            color: Color(0xFF3F51B5),
            vivid: true,
          );
          await tester.pump();
          final ctx = tester.element(containerFinder);
          final menuCol = DesktopTokens.menuSurface(ctx);
          final barCol = DesktopTokens.barSurface(ctx);
          expect(menuCol.a, closeTo(1.0, 1e-6));
          expect(menuCol.b, greaterThan(menuCol.r + 0.04));
          expect(barCol.a, closeTo(0.40, 0.02));
          expect(barCol.b, greaterThan(barCol.r + 0.02));

          // Like & Not Interested pill sits snugly beside short track title (not stranded)
          final titleRect = tester.getRect(find.text('Night Drive'));
          final actionsRect = tester.getRect(
            find.byKey(const ValueKey('desktop_player_track_actions')),
          );
          expect(actionsRect.left - titleRect.right, lessThan(40.0));

          expect(find.text('0:50'), findsOneWidget);
          expect(find.text('-2:30'), findsOneWidget);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    testWidgets(
      'times beside the seek bar, clamped hover tooltip, local preview drag, single seek on pointerup, and fullscreen hiding',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        WinPlatformService.instance.windowMinimized.value = false;
        WinPlatformService.instance.hiddenToTray.value = false;
        final fake = _FakeAudioHandler(
          initialTrack: _sampleTrack(),
          pos: const Duration(seconds: 60),
          dur: const Duration(seconds: 200),
        );
        audio = fake;
        final nav = DesktopNavController();
        addTearDown(() {
          nav.dispose();
          fake.dispose();
          debugDefaultTargetPlatformOverride = null;
        });

        try {
          tester.view.physicalSize = const Size(1000, 220);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          await tester.pumpWidget(
            MaterialApp(
              theme: polyTheme(resolveAccentColor('violet')),
              home: Scaffold(
                body: Align(
                  alignment: Alignment.bottomCenter,
                  child: DesktopPlayerBar(
                    nav: nav,
                    topHeadroom: DesktopPlayerBar.defaultTopHeadroom,
                    bottomHeadroom: DesktopPlayerBar.defaultBottomHeadroom,
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          expect(find.text('1:00'), findsOneWidget);
          expect(find.text('-2:20'), findsOneWidget);
          final tooltipFinder = find.byKey(
            const ValueKey('desktop_progress_hover_tooltip'),
          );
          expect(tooltipFinder, findsNothing);

          final bar = tester.getRect(
            find.byKey(const ValueKey('desktop_progress_scrub_zone')),
          );

          // Hover the left end of the seek bar
          final mouse = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await mouse.addPointer(location: Offset.zero);
          addTearDown(mouse.removePointer);

          await mouse.moveTo(Offset(bar.left + 12.0, bar.center.dy));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 160));

          // The tooltip stays inside the seek bar at both ends
          expect(tooltipFinder, findsOneWidget);
          final leftTip = tester.getRect(tooltipFinder);
          expect(leftTip.size, const Size(50.0, 22.0));
          expect(leftTip.left, closeTo(bar.left, 0.5));

          await mouse.moveTo(Offset(bar.right - 6.0, bar.center.dy));
          await tester.pump();
          expect(tester.getRect(tooltipFinder).right, closeTo(bar.right, 0.5));

          // Local preview during drag: zero seeks during move, 1 seek on up!
          final scrubCenterY = bar.center.dy;
          final dragStart = Offset(bar.left + 8.0 + (bar.width - 16.0) * 0.50, scrubCenterY);
          final dragMid = Offset(bar.left + 8.0 + (bar.width - 16.0) * 0.75, scrubCenterY);

          await mouse.moveTo(dragStart);
          await tester.pump();
          await mouse.down(dragStart);
          await tester.pump();
          await mouse.moveTo(dragMid);
          await tester.pump();

          expect(fake.seeks, isEmpty);
          // The elapsed time follows the drag: 75% of 200s = 2:30
          expect(find.text('2:30'), findsWidgets);

          // Release commits seek ONCE at ~150s
          await mouse.up();
          await tester.pump();
          expect(fake.seeks.length, 1);
          expect(fake.seeks.single.inSeconds, closeTo(150, 2));

          // Fullscreen player hides top scrubber, hit-zone
          nav.setFullscreenPlayer(true);
          await tester.pump();
          expect(
            find.byKey(const ValueKey('desktop_top_progress_paint')),
            findsNothing,
          );
          expect(
            find.byKey(const ValueKey('desktop_progress_scrub_zone')),
            findsNothing,
          );

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    testWidgets(
      'all companion modes render cleanly and Car reverses for 0.65s on rewind',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        final fake = _FakeAudioHandler(
          initialTrack: _sampleTrack(),
          pos: const Duration(seconds: 100),
          dur: const Duration(seconds: 200),
        );
        fake.setPlaying(true);
        audio = fake;
        final nav = DesktopNavController();
        addTearDown(() {
          nav.dispose();
          fake.dispose();
          debugDefaultTargetPlatformOverride = null;
        });

        try {
          tester.view.physicalSize = const Size(1000, 220);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          await tester.pumpWidget(
            MaterialApp(
              theme: polyTheme(resolveAccentColor('violet')),
              home: Scaffold(
                body: Align(
                  alignment: Alignment.bottomCenter,
                  child: DesktopPlayerBar(
                    nav: nav,
                    topHeadroom: DesktopPlayerBar.defaultTopHeadroom,
                    bottomHeadroom: DesktopPlayerBar.defaultBottomHeadroom,
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          Rect bar() => tester.getRect(
                find.byKey(const ValueKey('desktop_progress_scrub_zone')),
              );
          final mouse = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await mouse.addPointer(location: Offset.zero);
          addTearDown(mouse.removePointer);

          for (final mode in const <ProgressBarCompanion>[
            ProgressBarCompanion.car,
            ProgressBarCompanion.duck,
            ProgressBarCompanion.nyan,
            ProgressBarCompanion.cosmic,
          ]) {
            progressBarCompanion.value = mode;
            await tester.pump();
            await mouse.moveTo(bar().center);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 160));

            // Room above the strip to grab the sprite
            expect(bar().height, closeTo(34.0, 0.5));
          }

          // Car reversing on Left-Arrow hotkey bus for ~0.65s
          progressBarCompanion.value = ProgressBarCompanion.car;
          await tester.pump();

          DesktopTopProgressPainter readPainter() =>
              tester
                      .widget<CustomPaint>(
                        find.byKey(const ValueKey('desktop_top_progress_paint')),
                      )
                      .painter!
                  as DesktopTopProgressPainter;

          expect(readPainter().reversing, isFalse);

          DesktopPlayerBarBus.notifyRewind();
          await tester.pump();
          expect(readPainter().reversing, isTrue);

          await tester.pump(const Duration(milliseconds: 400));
          expect(readPainter().reversing, isTrue);

          await tester.pump(const Duration(milliseconds: 300));
          expect(readPainter().reversing, isFalse);

          // Car reversing also triggers when clicking to the left of current position
          final clickLeft = Offset(
            bar().left + 8.0 + (bar().width - 16.0) * 0.20,
            bar().center.dy,
          );
          await mouse.moveTo(clickLeft);
          await tester.pump();
          await mouse.down(clickLeft);
          await tester.pump();
          await mouse.up();
          await tester.pump();
          expect(readPainter().reversing, isTrue);

          await tester.pump(const Duration(milliseconds: 700));
          expect(readPainter().reversing, isFalse);

          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  });
}
