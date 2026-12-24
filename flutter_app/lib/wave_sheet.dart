// Consecutive-tracks streak fire badge («Chama de faixas seguidas»), vector flame icon,
// and M3 Expressive «Configurações da Minha Onda» subpage (WaveSettingsPage).

import 'package:flutter/material.dart';

import 'responsive.dart';
import 'smart_wave.dart';
import 'theme.dart' show isFlowSurfacePreset;

const _moodItems = <(int, String, IconData)>[
  (0, 'Qualquer', Icons.auto_awesome_rounded),
  (1, 'Triste', Icons.water_drop_rounded),
  (2, 'Animado', Icons.bolt_rounded),
  (3, 'Calmo', Icons.spa_rounded),
  (4, 'Sombrio', Icons.dark_mode_rounded),
];

const _charItems = <(int, String, IconData)>[
  (0, 'Tudo', Icons.all_inclusive_rounded),
  (1, 'Curtidas', Icons.favorite_rounded),
  (2, 'Desconhecido', Icons.explore_rounded),
  (3, 'Popular', Icons.trending_up_rounded),
];

String waveMoodLabel(int v) => _moodItems.firstWhere((e) => e.$1 == v, orElse: () => _moodItems[0]).$2;
String waveCharLabel(int v) => _charItems.firstWhere((e) => e.$1 == v, orElse: () => _charItems[0]).$2;

/// Zero-dependency crisp vector Poly Eye flame matching `assets/icons/streak_fire.svg`
/// (spiky Poly flame silhouette + iconic Poly almond eye core + pupil; supports optional [color] cutout mode for AOD).
class StreakFireIcon extends StatelessWidget {
  const StreakFireIcon({super.key, this.size = 16, this.color});

  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(
        size: Size.square(size),
        painter: StreakFirePainter(color: color),
      ),
    );
  }
}

class StreakFirePainter extends CustomPainter {
  const StreakFirePainter({this.color});

  final Color? color;

  static final Path _outerPath = _buildOuterPath();
  static final Path _eyePath = _buildEyePath();
  static final Path _pupilPath = _buildPupilPath();
  static final Path _cutoutSilhouette = _buildCutoutSilhouette();

  static Path _buildOuterPath() => Path()
    ..moveTo(11.4, 1.5)
    ..cubicTo(13.6, 4.0, 14.4, 6.5, 14.1, 8.8)
    ..cubicTo(15.2, 7.8, 16.5, 6.5, 17.3, 5.2)
    ..cubicTo(19.4, 8.2, 19.9, 11.4, 19.8, 14.4)
    ..cubicTo(19.6, 19.3, 16.2, 22.5, 12.0, 22.5)
    ..cubicTo(7.6, 22.5, 4.2, 19.2, 4.3, 14.4)
    ..cubicTo(4.3, 11.7, 4.6, 9.3, 5.0, 7.2)
    ..cubicTo(6.2, 8.2, 7.2, 9.1, 7.9, 9.5)
    ..cubicTo(8.2, 6.8, 9.4, 4.0, 11.4, 1.5)
    ..close();

  static Path _buildEyePath() => Path()
    ..moveTo(6.9, 16.4)
    ..quadraticBezierTo(11.9, 9.4, 17.1, 15.6)
    ..quadraticBezierTo(12.0, 15.6, 6.9, 16.4)
    ..close();

  static Path _buildPupilPath() =>
      Path()..addOval(Rect.fromCircle(center: const Offset(12.2, 14.1), radius: 1.58));

  static Path _buildCutoutSilhouette() {
    final withoutEye = Path.combine(PathOperation.difference, _outerPath, _eyePath);
    return Path.combine(PathOperation.union, withoutEye, _pupilPath);
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final sx = size.width / 24.0;
    final sy = size.height / 24.0;
    canvas.save();
    canvas.scale(sx, sy);

    final mono = color;
    if (mono != null) {
      canvas.drawPath(
        _cutoutSilhouette,
        Paint()
          ..color = mono
          ..style = PaintingStyle.fill
          ..isAntiAlias = true,
      );
      canvas.restore();
      return;
    }

    final outerPaint = Paint()
      ..style = PaintingStyle.fill
      ..isAntiAlias = true
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xFFFFE047), Color(0xFFFF7A00), Color(0xFFFF2E54)],
        stops: [0.0, 0.48, 1.0],
      ).createShader(const Rect.fromLTRB(4.2, 1.5, 19.9, 22.5));

    final eyePaint = Paint()
      ..style = PaintingStyle.fill
      ..isAntiAlias = true
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xFFFFFDF5), Color(0xFFFFE082)],
      ).createShader(const Rect.fromLTRB(6.9, 12.5, 17.1, 16.4));

    final pupilPaint = Paint()
      ..color = const Color(0xFF1E0613)
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    canvas.drawPath(_outerPath, outerPaint);
    canvas.drawPath(_eyePath, eyePaint);
    canvas.drawPath(_pupilPath, pupilPaint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant StreakFirePainter oldDelegate) => oldDelegate.color != color;
}

/// Consecutive-tracks streak pill (`[flame] 12`), shown only when [waveShowStreak]
/// is enabled and `streak > 0`.
class WaveStreakBadge extends StatelessWidget {
  const WaveStreakBadge({super.key, this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final layout = ScreenLayout.of(context);
    final ultra = layout.isUltraCompact;
    final flow = isFlowSurfacePreset();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return ClampedTextScale.chrome(
      child: ValueListenableBuilder<bool>(
        valueListenable: waveShowStreak,
        builder: (context, show, _) {
          if (!show) return const SizedBox.shrink();
          return ValueListenableBuilder<WaveStreakState>(
            valueListenable: waveStreak,
            builder: (context, st, _) {
              if (st.streak <= 0) return const SizedBox.shrink();
              final bg = flow
                  ? const Color(0xFFFF6D2E).withValues(alpha: 0.14)
                  : Color.alphaBlend(
                      const Color(0xFFFF6D2E).withValues(alpha: 0.16),
                      cs.surfaceContainerHighest,
                    );
              final fg = flow
                  ? (isDark ? const Color(0xFFF6F6F8) : const Color(0xFF101012))
                  : cs.onSurface;
              return Container(
                padding: EdgeInsets.symmetric(
                  horizontal: compact ? (ultra ? 8 : 10) : 12,
                  vertical: compact ? (ultra ? 4 : 5) : 6,
                ),
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: const Color(0xFFFF8A3D).withValues(alpha: flow ? 0.36 : 0.28),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    StreakFireIcon(size: compact ? (ultra ? 14 : 16) : 18),
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(
                        '${st.streak}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: compact ? (ultra ? 12 : 13) : 14,
                          fontWeight: FontWeight.w800,
                          color: fg,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }
}

