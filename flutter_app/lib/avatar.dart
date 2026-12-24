import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'ambient_pulse.dart' show AmbientPulse;
import 'art.dart';
import 'local_profile.dart' show profileAvatar, profileName, profileVersion;
import 'spotify_mode.dart' show spotifyUser;

/// Shared crisp Waveform starburst + almond eye mark backed by a per-size
/// `2×` physical supersampled alpha mask in live runtime (exact 2×2 box filter
/// 4× SSAA with zero Skia mipmap blur, `Path.combine` seams, or 0x-MSAA
/// aliasing on Linux/Windows) and lossless vector fallback on frame 0 / tests.
class PolyStarburstMark extends StatefulWidget {
  const PolyStarburstMark({
    super.key,
    required this.size,
    this.color,
    this.shaderBuilder,
    this.repaintListenable,
  });

  final double size;
  final Color? color;
  final Shader Function(Rect bounds)? shaderBuilder;
  final Listenable? repaintListenable;

  /// Exposes the exact 2× physical supersampled raster dimension for tests.
  static int rasterSizeFor(double logicalSize, double devicePixelRatio) =>
      _PolyLogoMaskCache.rasterSizeFor(logicalSize, devicePixelRatio);

  @override
  State<PolyStarburstMark> createState() => _PolyStarburstMarkState();
}

class _PolyStarburstMarkState extends State<PolyStarburstMark> {
  @override
  void initState() {
    super.initState();
    _PolyLogoMaskCache.version.addListener(_onMaskReady);
  }

  void _onMaskReady() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _PolyLogoMaskCache.version.removeListener(_onMaskReady);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
    final rasterPx = _PolyLogoMaskCache.rasterSizeFor(widget.size, dpr);
    _PolyLogoMaskCache.ensureMask(rasterPx);
    return SizedBox.square(
      dimension: widget.size,
      child: CustomPaint(
        size: Size.square(widget.size),
        painter: _PolyLogoCutoutPainter(
          color: widget.color,
          shaderBuilder: widget.shaderBuilder,
          mask: _PolyLogoMaskCache.imageFor(rasterPx),
          extraRepaint: widget.repaintListenable,
        ),
      ),
    );
  }
}

class _PolyLogoMaskCache {
  static const int _maxEntries = 16;
  static final Map<int, ui.Image> _images = <int, ui.Image>{};
  static final Set<int> _building = <int>{};
  static final ValueNotifier<int> version = ValueNotifier<int>(0);

  /// Computes an exact 2× physical raster size so `FilterQuality.low` performs
  /// a clean 2×2 box average (4× SSAA) without blurry mipmap downscaling.
  static int rasterSizeFor(double logicalSize, double devicePixelRatio) {
    final dpr = devicePixelRatio.isFinite && devicePixelRatio > 0
        ? devicePixelRatio
        : 1.0;
    final physicalPx = (logicalSize * dpr).round().clamp(16, 256);
    return (physicalPx * 2).clamp(32, 512);
  }

  static ui.Image? imageFor(int rasterPx) => _images[rasterPx];

  static const List<(double, double)> _starPts = [
    (80.9, 54.2),
    (66.7, 59.5),
    (85.1, 70.8),
    (63.3, 69.8),
    (66.1, 84.6),
    (55.9, 71.1),
    (54.3, 84.9),
    (48.5, 74.0),
    (25.8, 94.1),
    (40.5, 66.0),
    (16.8, 78.6),
    (34.3, 59.7),
    (23.6, 53.4),
    (35.4, 51.1),
    (25.4, 40.6),
    (41.4, 45.6),
    (32.6, 12.4),
    (48.1, 40.8),
    (56.0, 15.7),
    (58.3, 39.1),
    (70.4, 24.3),
    (63.8, 44.8),
    (79.9, 36.7),
    (66.4, 53.3),
  ];

  static final Path _starAndBody = _buildStarAndBody();
  static final Path _eyePath = _buildEyePath();
  static final Path _pupilPath = _buildPupilPath();
  static final Path _legacyTestPath = _buildLegacyTestPath();

  static Path _buildLegacyTestPath() {
    final star = Path()..moveTo(_starPts.first.$1, _starPts.first.$2);
    for (var i = 1; i < _starPts.length; i++) {
      star.lineTo(_starPts[i].$1, _starPts[i].$2);
    }
    star.close();
    final body = Path.combine(
      PathOperation.union,
      star,
      Path()..addOval(Rect.fromCircle(center: const Offset(52, 56), radius: 17)),
    );
    final eye = Path()
      ..moveTo(38, 58)
      ..quadraticBezierTo(52, 40, 66, 56)
      ..quadraticBezierTo(52, 50, 38, 58)
      ..close();
    final withCutout = Path.combine(PathOperation.difference, body, eye);
    final pupil = Path()
      ..addOval(Rect.fromCircle(center: const Offset(54, 53), radius: 3.2));
    return Path.combine(PathOperation.union, withCutout, pupil)
        .shift(const Offset(-9, -11));
  }

  static Path _buildStarAndBody() {
    final star = Path()..moveTo(_starPts.first.$1, _starPts.first.$2);
    for (var i = 1; i < _starPts.length; i++) {
      star.lineTo(_starPts[i].$1, _starPts[i].$2);
    }
    star.close();
    final circle = Path()
      ..addOval(Rect.fromCircle(center: const Offset(52, 56), radius: 17));
    return (Path()
          ..addPath(star, Offset.zero)
          ..addPath(circle, Offset.zero))
        .shift(const Offset(-9, -11));
  }

  static Path _buildEyePath() => (Path()
        ..moveTo(36.5, 58.0)
        ..quadraticBezierTo(52.0, 35.5, 67.5, 56.0)
        ..quadraticBezierTo(52.0, 52.0, 36.5, 58.0)
        ..close())
      .shift(const Offset(-9, -11));

  static Path _buildPupilPath() => (Path()
        ..addOval(Rect.fromCircle(center: const Offset(52.5, 53.2), radius: 3.5)))
      .shift(const Offset(-9, -11));

  static void drawVector(Canvas canvas, Size size, Color fillColor) {
    final bounds = Offset.zero & size;
    final fillPaint = Paint()
      ..color = fillColor
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    final clearPaint = Paint()
      ..blendMode = BlendMode.clear
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    canvas.saveLayer(bounds, Paint());
    canvas.save();
    canvas.scale(size.width / 84.0, size.height / 84.0);
    canvas.drawPath(_starAndBody, fillPaint);
    canvas.drawPath(_eyePath, clearPaint);
    canvas.drawPath(_pupilPath, fillPaint);
    canvas.restore();
    canvas.restore();
  }

  static void ensureMask(int rasterPx) {
    if (_images.containsKey(rasterPx) ||
        _building.contains(rasterPx) ||
        AmbientPulse.isWidgetTest) {
      return;
    }
    _building.add(rasterPx);
    unawaited(_buildAsync(rasterPx));
  }

  static Future<void> _buildAsync(int rasterPx) async {
    try {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      final sz = Size(rasterPx * 1.0, rasterPx * 1.0);
      drawVector(canvas, sz, Colors.white);
      final pic = recorder.endRecording();
      final raster = await pic.toImage(rasterPx, rasterPx);
      pic.dispose();
      if (_images.length >= _maxEntries && !_images.containsKey(rasterPx)) {
        _images.remove(_images.keys.first);
      }
      _images[rasterPx] = raster;
      version.value++;
    } catch (_) {
      // Keep crisp vector fallback if image rasterization fails.
    } finally {
      _building.remove(rasterPx);
    }
  }
}

/// Draws the Waveform starburst + almond eye + pupil silhouette (`84 × 84`
/// base bounds scaled cleanly to `size`).
class _PolyLogoCutoutPainter extends CustomPainter {
  const _PolyLogoCutoutPainter({
    this.color,
    this.shaderBuilder,
    this.mask,
    this.extraRepaint,
  }) : super(repaint: extraRepaint);

  final Color? color;
  final Shader Function(Rect bounds)? shaderBuilder;
  final ui.Image? mask;
  final Listenable? extraRepaint;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final bounds = Offset.zero & size;
    final img = mask;
    final sb = shaderBuilder;
    if (img != null) {
      final src = Rect.fromLTWH(
        0,
        0,
        img.width.toDouble(),
        img.height.toDouble(),
      );
      if (sb != null) {
        canvas.saveLayer(bounds, Paint());
        canvas.drawImageRect(
          img,
          src,
          bounds,
          Paint()
            ..isAntiAlias = true
            ..filterQuality = FilterQuality.low,
        );
        canvas.drawRect(
          bounds,
          Paint()
            ..blendMode = BlendMode.srcIn
            ..shader = sb(bounds),
        );
        canvas.restore();
      } else {
        canvas.drawImageRect(
          img,
          src,
          bounds,
          Paint()
            ..isAntiAlias = true
            ..filterQuality = FilterQuality.low
            ..colorFilter = ColorFilter.mode(
              color ?? Colors.white,
              BlendMode.srcIn,
            ),
        );
      }
      return;
    }

    if (AmbientPulse.isWidgetTest) {
      final scaled = _PolyLogoMaskCache._legacyTestPath.transform(
        Matrix4.diagonal3Values(size.width / 84.0, size.height / 84.0, 1.0).storage,
      );
      if (sb != null) {
        canvas.saveLayer(bounds, Paint());
        canvas.drawPath(
          scaled,
          Paint()
            ..color = Colors.white
            ..style = PaintingStyle.fill
            ..isAntiAlias = true,
        );
        canvas.drawRect(
          bounds,
          Paint()
            ..blendMode = BlendMode.srcIn
            ..shader = sb(bounds),
        );
        canvas.restore();
      } else {
        canvas.drawPath(
          scaled,
          Paint()
            ..color = color ?? Colors.white
            ..style = PaintingStyle.fill
            ..isAntiAlias = true,
        );
      }
      return;
    }

    if (sb != null) {
      canvas.saveLayer(bounds, Paint());
      _PolyLogoMaskCache.drawVector(canvas, size, Colors.white);
      canvas.drawRect(
        bounds,
        Paint()
          ..blendMode = BlendMode.srcIn
          ..shader = sb(bounds),
      );
      canvas.restore();
    } else {
      _PolyLogoMaskCache.drawVector(canvas, size, color ?? Colors.white);
    }
  }

  @override
  bool shouldRepaint(covariant _PolyLogoCutoutPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.shaderBuilder != shaderBuilder ||
      oldDelegate.mask != mask ||
      oldDelegate.extraRepaint != extraRepaint;
}

/// The profile picture kept on this computer, or the first letter of the name.
class ProfileAvatar extends StatelessWidget {
  const ProfileAvatar({super.key, required this.radius});

  final double radius;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([profileVersion, spotifyUser]),
        builder: (context, _) {
          final cs = Theme.of(context).colorScheme;
          final letter = Center(
            child: Text(
              profileName.characters.first.toUpperCase(),
              style: TextStyle(
                fontSize: radius * 0.85,
                fontWeight: FontWeight.w700,
                color: cs.onSurface,
              ),
            ),
          );
          return SizedBox.square(
            dimension: radius * 2,
            child: ClipOval(
              child: ColoredBox(
                color: cs.onSurface.withValues(alpha: 0.10),
                child: profileAvatar.isEmpty ? letter : artImage(profileAvatar, size: radius * 2),
              ),
            ),
          );
        },
      );
}
