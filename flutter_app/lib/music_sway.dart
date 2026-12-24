import 'ambient_pulse.dart';
import 'src/rust/api/win_audio.dart' show winAudioBeat;

/// Turns the beat of the playing song into motion for the colored wave.
class MusicSway {
  /// 0-1: swells with the bass, quick to rise and slow to fall.
  double bass = 0;

  /// About -1 to 1: every beat pushes it to the other side and it swings back.
  double sway = 0;

  double _velocity = 0;
  double _side = 1;
  int? _beats;

  /// Without [playing] it comes to rest at zero.
  void step(double dt, {required bool playing, double level = 0, int beats = 0}) {
    final target = playing ? level : 0.0;
    bass += (target - bass) * (dt * (target > bass ? 22 : 5)).clamp(0.0, 1.0);

    if (playing && _beats != null && beats != _beats) {
      _velocity += _side * 7;
      _side = -_side;
    }
    _beats = beats;
    // A damped spring, in steps short enough to stay stable on slow frames.
    for (var left = dt; left > 0; left -= 0.02) {
      final h = left < 0.02 ? left : 0.02;
      _velocity += (-49 * sway - 5 * _velocity) * h;
      sway += _velocity * h;
    }
  }

  static double _readAt = -1;
  static (double, int) _last = (0, 0);

  /// The beat right now, read once per frame however many waves are on screen.
  static (double, int) read() {
    final now = AmbientPulse.instance.elapsedSec;
    if (now != _readAt) {
      _readAt = now;
      _last = winAudioBeat();
    }
    return _last;
  }
}
