import 'package:flutter_test/flutter_test.dart';
import 'package:waveform/music_sway.dart';

void main() {
  test('beats swing the wave to both sides and it rests when the song stops', () {
    final m = MusicSway();
    var min = 0.0, max = 0.0, topBass = 0.0;
    for (var i = 0; i < 400; i++) {
      // A beat every half second.
      m.step(0.027, playing: true, level: i % 18 < 4 ? 0.9 : 0.1, beats: i ~/ 18);
      if (m.sway < min) min = m.sway;
      if (m.sway > max) max = m.sway;
      if (m.bass > topBass) topBass = m.bass;
    }
    expect(min, inInclusiveRange(-1.3, -0.3));
    expect(max, inInclusiveRange(0.3, 1.3));
    expect(topBass, greaterThan(0.6));

    for (var i = 0; i < 150; i++) {
      m.step(0.027, playing: false, level: 0.9, beats: 99 + i);
    }
    expect(m.sway.abs(), lessThan(0.01));
    expect(m.bass, lessThan(0.01));
  });
}
