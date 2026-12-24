// Shared reactive borderless «Luz de seda» silk wave engine & cross-pane
// desktop bridge for Waveform (Home «Minha Onda», Search Spotlights, Artist /
// Album / Playlist / Collection / Profile heroes, and Player Bar).
//
// Design principles:
// - Zero hard borders: feathered radial ambient glow and 3-layer silk audio
//   strands fade completely to alpha=0 strictly before widget edges.
// - Reactive to ANY playing track (`audio.player.playing`): waves smoothly swell
//   and glide while music plays (with extra boost for featured/active items) and
//   smoothly settle to a complete 0% GPU halt when paused or stopped.
// - Driven solely by `AmbientPulse` via a repaint `ValueNotifier<double>` inside
//   a `RepaintBoundary` so zero widget rebuilds happen per frame.
import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;

import 'ambient_pulse.dart' show AmbientPulse;
import 'anim_settings.dart' show AnimationQuality, animQuality, isReducedMotion;
import 'audio.dart' show PolyAudioHandler;
import 'desktop/desktop_motion.dart' show DesktopSmoothScrollWrapper;
import 'main.dart' show audio;
import 'theme.dart' show isDualAccentPreset;

PolyAudioHandler? _safeWaveAudio() {
  try {
    return audio;
  } catch (_) {
    return null;
  }
}

/// Geometry & opacity snapshot reported by `DesktopHomeView`'s «Minha Onda» stage
/// so `DesktopShell` can paint one continuous, unbroken silk wave across the
/// Left Sidebar, Center Main Pane, and Right Queue Panel with zero seams.
class DesktopWaveBridgeMetrics {
  const DesktopWaveBridgeMetrics({
    required this.top,
    required this.height,
    required this.centerLeft,
    required this.centerRight,
    required this.visibilityAlpha,
    required this.boosted,
  });

  final double top;
  final double height;
  final double centerLeft;
  final double centerRight;
  final double visibilityAlpha;
  final bool boosted;

  bool closelyEquals(DesktopWaveBridgeMetrics other) =>
      (top - other.top).abs() < 0.75 &&
      (height - other.height).abs() < 0.75 &&
      (centerLeft - other.centerLeft).abs() < 0.75 &&
      (centerRight - other.centerRight).abs() < 0.75 &&
      (visibilityAlpha - other.visibilityAlpha).abs() < 0.015 &&
      boosted == other.boosted;
}

/// Coordinates the full-window cross-pane silk wave between `DesktopShell` and
/// `DesktopHomeView`.
class DesktopWaveBridge {
  DesktopWaveBridge._();

  static final ValueNotifier<DesktopWaveBridgeMetrics?> metrics =
      ValueNotifier<DesktopWaveBridgeMetrics?>(null);

  static GlobalKey? shellPanesKey;
  static int _gen = 0;

  static bool get isHosted => shellPanesKey?.currentContext != null;

  static void publish(DesktopWaveBridgeMetrics? next) {
    _gen++;
    final prev = metrics.value;
    if (prev == null && next == null) return;
    if (prev != null && next != null && prev.closelyEquals(next)) return;
    metrics.value = next;
  }

  /// Clears metrics safely: defers notification when called during
  /// build/layout/unmount (`persistentCallbacks`) so ancestor
  /// `ValueListenableBuilder`s are never marked dirty mid-frame.
  static void clear() {
    if (metrics.value == null) return;
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks ||
        phase == SchedulerPhase.midFrameMicrotasks) {
      final token = ++_gen;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_gen == token && metrics.value != null) {
          metrics.value = null;
        }
      });
      return;
    }
    _gen++;
    metrics.value = null;
  }
}

/// Computes a refined, luminous complementary satin palette for the Home
/// «Minha Onda» wave so it stays vibrant and legible even over bright frosted
/// vivid gradients without clashing with foreground UI buttons.
({Color primary, Color secondary, Color deepGlow}) calmHomeWavePalette(
  ColorScheme cs, {
  bool vivid = false,
}) {
  if (isDualAccentPreset()) {
    return (
      primary: Color.lerp(cs.primary, Colors.white, vivid ? 0.25 : 0.14) ??
          cs.primary,
      secondary: Color.lerp(cs.tertiary, const Color(0xFFFF6675), vivid ? 0.24 : 0.14) ??
          cs.tertiary,
      deepGlow: cs.tertiaryContainer,
    );
  }
  final hsl = HSLColor.fromColor(cs.primary.withValues(alpha: 1.0));
  final isRedFamily = hsl.hue <= 16.0 || hsl.hue >= 340.0;
  final shiftedHue = isRedFamily
      ? (hsl.hue - 8.0 + 360.0) % 360.0
      : (hsl.hue + 18.0) % 360.0;
  final secondaryHue = isRedFamily
      ? (hsl.hue - 24.0 + 360.0) % 360.0
      : (shiftedHue + 34.0) % 360.0;
  final softSat = (hsl.saturation * (vivid ? 0.80 : 0.68)).clamp(0.30, 0.76);
  return (
    primary: HSLColor.fromAHSL(
      1.0,
      shiftedHue,
      softSat,
      vivid ? 0.84 : 0.78,
    ).toColor(),
    secondary: HSLColor.fromAHSL(
      1.0,
      secondaryHue,
      (softSat * 0.88).clamp(0.24, 0.68),
      vivid ? 0.87 : 0.81,
    ).toColor(),
    deepGlow: HSLColor.fromAHSL(
      1.0,
      shiftedHue,
      (softSat * 0.72).clamp(0.18, 0.48),
      0.30,
    ).toColor(),
  );
}

/// Reusable borderless reactive 3-layer silk wave + optional feathered ambient glow.
class PolySilkWave extends StatefulWidget {
  const PolySilkWave({
    super.key,
    this.showGlow = true,
    this.showStrands = true,
    this.boosted = false,
    this.hovered = false,
    this.intensity = 1.0,
    this.amplitudeScale = 1.0,
    this.verticalCenter = 0.50,
    this.layerSpread = 0.13,
    this.accentOverride,
    this.secondaryOverride,
    this.deepGlowOverride,
    this.isPlayingOverride,
    this.visibleListenable,
    this.pauseOnDesktopScroll = false,
    this.crossPaneCenterLeft,
    this.crossPaneCenterRight,
  });

  final bool showGlow;
  final bool showStrands;
  final bool boosted;
  final bool hovered;
  final double intensity;
  final double amplitudeScale;
  final double verticalCenter;
  final double layerSpread;
  final Color? accentOverride;
  final Color? secondaryOverride;
  final Color? deepGlowOverride;
  final bool? isPlayingOverride;
  final ValueListenable<bool>? visibleListenable;
  final bool pauseOnDesktopScroll;
  final double? crossPaneCenterLeft;
  final double? crossPaneCenterRight;

  @override
  State<PolySilkWave> createState() => _PolySilkWaveState();
}

class _PolySilkWaveState extends State<PolySilkWave> {
  final ValueNotifier<double> _phase = ValueNotifier<double>(0.72);
  double _energy = 0.0;
  bool _audioPlaying = false;
  bool _pulseSubscribed = false;
  bool _pulseHighRate = false;
  StreamSubscription<bool>? _playSub;

  static const bool _rendersVisualWave = false;

  bool get _anyPlaying => widget.isPlayingOverride ?? _audioPlaying;

  double get _targetEnergy {
    if (!_anyPlaying) return 0.0;
    return widget.boosted ? 1.0 : 0.82;
  }

  @override
  void initState() {
    super.initState();
    if (!_rendersVisualWave) return;
    _syncAudio();
    _energy = _targetEnergy;
    _hookAudio();
    animQuality.addListener(_onExternalChange);
    widget.visibleListenable?.addListener(_onExternalChange);
    if (widget.pauseOnDesktopScroll) {
      DesktopSmoothScrollWrapper.scrollingListenable
          .addListener(_onExternalChange);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_rendersVisualWave) return;
    _syncPulse();
  }

  @override
  void didUpdateWidget(covariant PolySilkWave oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_rendersVisualWave) return;
    if (oldWidget.visibleListenable != widget.visibleListenable) {
      oldWidget.visibleListenable?.removeListener(_onExternalChange);
      widget.visibleListenable?.addListener(_onExternalChange);
    }
    if (oldWidget.pauseOnDesktopScroll != widget.pauseOnDesktopScroll) {
      if (oldWidget.pauseOnDesktopScroll) {
        DesktopSmoothScrollWrapper.scrollingListenable
            .removeListener(_onExternalChange);
      }
      if (widget.pauseOnDesktopScroll) {
        DesktopSmoothScrollWrapper.scrollingListenable
            .addListener(_onExternalChange);
      }
    }
    if (oldWidget.isPlayingOverride != widget.isPlayingOverride ||
        oldWidget.boosted != widget.boosted ||
        oldWidget.showStrands != widget.showStrands) {
      _syncPulse();
    }
  }

  @override
  void deactivate() {
    _unsubscribePulse();
    super.deactivate();
  }

  @override
  void dispose() {
    _unsubscribePulse();
    if (_rendersVisualWave) {
      animQuality.removeListener(_onExternalChange);
      widget.visibleListenable?.removeListener(_onExternalChange);
      if (widget.pauseOnDesktopScroll) {
        DesktopSmoothScrollWrapper.scrollingListenable
            .removeListener(_onExternalChange);
      }
    }
    _playSub?.cancel();
    _phase.dispose();
    super.dispose();
  }

  void _syncAudio() {
    final h = _safeWaveAudio();
    _audioPlaying = h?.player.playing ?? false;
  }

  void _hookAudio() {
    final h = _safeWaveAudio();
    if (h == null) return;
    _playSub = h.player.playingStream.distinct().listen((playing) {
      if (!mounted) return;
      if (_audioPlaying != playing) {
        _audioPlaying = playing;
        _syncPulse();
      }
    });
  }

  void _onExternalChange() {
    if (mounted) _syncPulse();
  }

  bool _canTick() {
    if (!_rendersVisualWave) return false;
    if (!mounted || AmbientPulse.isWidgetTest) return false;
    if (animQuality.value == AnimationQuality.off) return false;
    if (MediaQuery.disableAnimationsOf(context)) return false;
    if (!TickerMode.valuesOf(context).enabled) return false;
    if (widget.visibleListenable != null && !widget.visibleListenable!.value) {
      return false;
    }
    if (widget.pauseOnDesktopScroll && DesktopSmoothScrollWrapper.isScrolling) {
      return false;
    }
    return true;
  }

  void _syncPulse() {
    final target = _targetEnergy;
    final settling = (_energy - target).abs() > 0.008;
    final shouldTick = _canTick() && (_anyPlaying || settling);

    if (!shouldTick) {
      _unsubscribePulse();
      final pausedForScrollOrOffscreen =
          (widget.visibleListenable != null && !widget.visibleListenable!.value) ||
              (widget.pauseOnDesktopScroll &&
                  DesktopSmoothScrollWrapper.isScrolling);
      if (!pausedForScrollOrOffscreen && (_energy - target).abs() > 1e-4) {
        _energy = target;
        _phase.value += 1e-6;
      }
      return;
    }

    final highRate = widget.boosted || settling || !isReducedMotion;
    if (_pulseSubscribed && _pulseHighRate == highRate) return;
    AmbientPulse.instance.subscribe(_onPulse, highRate: highRate);
    _pulseSubscribed = true;
    _pulseHighRate = highRate;
  }

  void _unsubscribePulse() {
    if (!_pulseSubscribed) return;
    AmbientPulse.instance.unsubscribe(_onPulse);
    _pulseSubscribed = false;
  }

  void _onPulse() {
    if (!mounted) {
      _unsubscribePulse();
      return;
    }
    final dt = AmbientPulse.instance.lastDtSec;
    final target = _targetEnergy;
    if ((_energy - target).abs() > 0.004) {
      final step = (dt * 4.4).clamp(0.0, 1.0);
      _energy += (target - _energy) * step;
    } else {
      _energy = target;
    }

    if (!_anyPlaying && _energy <= 0.006) {
      _energy = 0.0;
      _phase.value += 1e-6;
      _unsubscribePulse();
      return;
    }

    final speed = (0.38 + 1.15 * _energy) * (widget.boosted ? 1.08 : 1.0);
    _phase.value += dt * speed;
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

/// Full-window cross-pane silk wave overlay hosted inside `DesktopShell`'s
/// 3-pane `Stack`. Stretches «Minha Onda»'s 3-layer silk ribbons continuously
/// into the left sidebar and right queue panel with zero seams.
class DesktopCrossPaneSilkWaveOverlay extends StatelessWidget {
  const DesktopCrossPaneSilkWaveOverlay({
    super.key,
    required this.isHomeTab,
  });

  final bool isHomeTab;

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
