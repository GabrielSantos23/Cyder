import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waveform/desktop/audio_devices.dart';
import 'package:waveform/spotify_mode.dart';
import 'package:waveform/src/rust/api/spotify.dart';

SpotifyPlayback _playing({bool playing = true}) => SpotifyPlayback(
      devices: const [
        SpotifyDevice(id: 'a', name: 'Celular da Ana', kind: 'phone', active: true, volume: 0.3),
        SpotifyDevice(id: 'b', name: 'Sala', kind: 'speaker', active: false),
      ],
      playing: playing,
      uri: 'spotify:track:y',
      durationSec: 266,
      positionSec: 10,
      shuffle: false,
      repeat: false,
      repeatOne: false,
      title: 'Yellow',
      artist: 'Coldplay',
    );

void main() {
  test('only music playing on another device counts as elsewhere', () {
    expect(listeningElsewhere(null, here: false), isNull);
    expect(listeningElsewhere(_playing(), here: false)?.name, 'Celular da Ana');
    expect(listeningElsewhere(_playing(), here: true), isNull);
    expect(listeningElsewhere(_playing(playing: false), here: false), isNull);
  });

  testWidgets('the button names the other device and lists where to play', (tester) async {
    addTearDown(() {
      spotifyPlayback.value = null;
      audioOutput.value = null;
    });
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topRight,
          child: AudioDevicesButton(listOutputs: () async => ['Fones', 'Monitor']),
        ),
      ),
    ));
    expect(find.textContaining('Ouvindo em'), findsNothing);
    spotifyPlayback.value = _playing();
    audioOutput.value = 'Fones';
    await tester.pump();
    expect(find.text('Ouvindo em Celular da Ana'), findsOneWidget);
    await tester.tap(find.byType(AudioDevicesButton));
    await tester.pumpAndSettle();
    for (final text in ['Yellow • Coldplay', 'Padrão do sistema', 'Fones', 'Monitor', 'Celular da Ana', 'Sala']) {
      expect(find.text(text), findsOneWidget, reason: text);
    }
    // One output of this computer and one Spotify device.
    expect(find.byIcon(Icons.check_rounded), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });
}
