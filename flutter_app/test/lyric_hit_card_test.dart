import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waveform/anim_settings.dart';
import 'package:waveform/desktop/win_platform_service.dart';
import 'package:waveform/search_extras.dart';
import 'package:waveform/silk_wave.dart';
import 'package:waveform/src/rust/api/core.dart';

Track _sampleTrack({
  String title = 'Телепорт',
  String artist = 'Иван Дорн',
  String? artwork = 'https://example.com/cover.jpg',
}) =>
    Track(
      id: 'trk-1',
      source: 'youtube',
      title: title,
      artist: artist,
      durationSec: 245,
      artwork: artwork,
      url: 'https://example.com/track/1',
    );

void main() {
  tearDown(() {
    animQuality.value = AnimationQuality.smooth;
    animPausePolicy.value = AnimPausePolicy.unfocused;
    WinPlatformService.instance.debugResetWindowState();
    DesktopWaveBridge.clear();
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('LyricHitCard places compact cover on the left, omits lyric quote & kicker, and toggles play/menu', (tester) async {
    var playTaps = 0;
    var menuTaps = 0;
    var playing = false;

    await tester.binding.setSurfaceSize(const Size(920, 420));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    Widget buildHost() => MaterialApp(
      theme: ThemeData.dark(useMaterial3: true),
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 860,
            child: LyricHitCard(
              track: _sampleTrack(),
              line: 'Я придумал телепорт, время non-stop',
              query: 'я придумал телефон время',
              isPlayingOverride: playing,
              onPlayTap: () => playTaps++,
              onMenuTap: () => menuTaps++,
            ),
          ),
        ),
      ),
    );

    await tester.pumpWidget(buildHost());
    await tester.pump();

    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
    expect(find.byIcon(Icons.pause_rounded), findsNothing);
    expect(find.text('Телепорт'), findsOneWidget);
    expect(find.text('Иван Дорн'), findsOneWidget);

    // Kicker and lyric quote line are intentionally omitted.
    expect(find.textContaining('verso'), findsNothing);
    expect(find.textContaining('non-stop'), findsNothing);

    // Cover is slightly smaller (58px desktop) and positioned left of title.
    final coverLeft = tester.getTopLeft(find.byIcon(Icons.music_note_rounded)).dx;
    final titleLeft = tester.getTopLeft(find.text('Телепорт')).dx;
    final playLeft = tester.getTopLeft(find.byIcon(Icons.play_arrow_rounded)).dx;
    expect(coverLeft, lessThan(titleLeft));
    expect(titleLeft, lessThan(playLeft));

    await tester.tap(find.byIcon(Icons.play_arrow_rounded));
    await tester.pump();
    expect(playTaps, 1);

    await tester.tap(find.byIcon(Icons.more_vert_rounded));
    await tester.pump();
    expect(menuTaps, 1);

    playing = true;
    await tester.pumpWidget(buildHost());
    await tester.pump();
    expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
    expect(find.byIcon(Icons.play_arrow_rounded), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('AnimPausePolicy controls WinPlatformService.shouldRunAmbientMotion cleanly', () async {
    expect(parseAnimPausePolicy(null), AnimPausePolicy.unfocused);
    expect(parseAnimPausePolicy('minimized'), AnimPausePolicy.minimized);
    expect(parseAnimPausePolicy('never'), AnimPausePolicy.never);

    final win = WinPlatformService.instance;
    win.debugResetWindowState();

    // Unfocused but visible:
    await win.debugHandleMethodCall(
      const MethodCall('onWindowStateChanged', {
        'maximized': false,
        'minimized': false,
        'focused': false,
      }),
    );
    animPausePolicy.value = AnimPausePolicy.unfocused;
    expect(win.shouldRunAmbientMotion, isFalse);

    animPausePolicy.value = AnimPausePolicy.minimized;
    expect(win.shouldRunAmbientMotion, isTrue);

    animPausePolicy.value = AnimPausePolicy.never;
    expect(win.shouldRunAmbientMotion, isTrue);

    // Minimized:
    await win.debugHandleMethodCall(
      const MethodCall('onWindowStateChanged', {
        'maximized': false,
        'minimized': true,
        'focused': false,
      }),
    );
    animPausePolicy.value = AnimPausePolicy.minimized;
    expect(win.shouldRunAmbientMotion, isFalse);

    animPausePolicy.value = AnimPausePolicy.never;
    expect(win.shouldRunAmbientMotion, isTrue);
  });

}
