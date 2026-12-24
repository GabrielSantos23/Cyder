// The app's background gradient & profile theme: off, a colour, or a cover (the first
// pinned showcase track or a picked cover) plus optional synced accent colour — matching
// Desktop & Mobile Web. Stored in `profile_theme_v1` and synced as `profile_theme`.
import 'dart:async' show unawaited;
import 'dart:convert';
import 'dart:core';
import 'dart:core' as core;

import 'package:flutter/material.dart';

import 'anim_settings.dart' show AnimationQuality, animQuality;
import 'api.dart' show Api;
import 'art.dart' show SoftBlurredCover;
import 'color_pipette.dart' show colorToHex;
import 'src/rust/api/core.dart' show Track;
import 'src/rust/api/library.dart' show favorites, getSetting, setSetting;
import 'theme.dart' show resolveAccentColor, themeAccent, wallpaperSeed;

const gradientKey = 'profile_theme_v1';
const gradientColors = [
  Color(0xFF8B6CFF),
  Color(0xFF6366F1),
  Color(0xFF4F8DFF),
  Color(0xFF38BDF8),
  Color(0xFF2EC4B6),
  Color(0xFF3FBF7F),
  Color(0xFF84CC16),
  Color(0xFFF59E0B),
  Color(0xFFFF8A3D),
  Color(0xFFEF4444),
  Color(0xFFFF5C9A),
  Color(0xFFD946EF),
  Color(0xFF0A0A0D), // Pure black
  Color(0xFF71717A), // Neutral gray
  Color(0xFFF4F4F5), // Pure white
];

/// Returns true for achromatic / neutral colors (black, gray, white) whose
/// gradient glow must stay 100% monochrome (`saturation == 0`) with zero tint
/// from the app's primary accent color.
bool isNeutralGradientColor(Color c) {
  final opaque = c.withValues(alpha: 1.0);
  final hsl = HSLColor.fromColor(opaque);
  final hsv = HSVColor.fromColor(opaque);
  return hsl.saturation <= 0.08 ||
      (hsv.value <= 0.12 && hsv.saturation <= 0.25) ||
      (hsl.lightness >= 0.94 && hsl.saturation <= 0.25);
}

/// Resolves the gradient backdrop's `(primaryGlow, secondaryGlow, baseSurface)`
/// without bleeding the primary accent color into custom color backgrounds or
/// clamping neutral gray/black/white up into red (`hue = 0°`).
({Color primary, Color secondary, Color surface, bool neutral})
    resolveGradientBackdropPalette({
  required Color rawColor,
  required Color themeSurface,
  required bool vivid,
  required bool isColorMode,
  required Color fallbackTertiary,
}) {
  final opaque = rawColor.withValues(alpha: 1.0);
  final rawHsl = HSLColor.fromColor(opaque);
  final isDarkTheme =
      ThemeData.estimateBrightnessForColor(themeSurface) == Brightness.dark;

  if (isColorMode && isNeutralGradientColor(opaque)) {
    final l = rawHsl.lightness;
    if (l <= 0.14) {
      // Pure black: deep monochrome obsidian with zero hue tint.
      final baseSurf =
          isDarkTheme ? const Color(0xFF060606) : const Color(0xFF141414);
      final p = HSLColor.fromAHSL(1.0, 0.0, 0.0, vivid ? 0.11 : 0.07).toColor();
      final s = HSLColor.fromAHSL(1.0, 0.0, 0.0, vivid ? 0.06 : 0.04).toColor();
      return (primary: p, secondary: s, surface: baseSurf, neutral: true);
    }
    if (l >= 0.80) {
      // Pure white: crisp neutral silver-white mist, zero accent tint.
      final baseSurf =
          isDarkTheme ? const Color(0xFF121212) : const Color(0xFFF6F6F6);
      final p = HSLColor.fromAHSL(
        1.0,
        0.0,
        0.0,
        isDarkTheme ? (vivid ? 0.82 : 0.64) : (vivid ? 0.96 : 0.90),
      ).toColor();
      final s = HSLColor.fromAHSL(
        1.0,
        0.0,
        0.0,
        isDarkTheme ? (vivid ? 0.62 : 0.46) : (vivid ? 0.88 : 0.82),
      ).toColor();
      return (primary: p, secondary: s, surface: baseSurf, neutral: true);
    }
    // Neutral gray: strictly saturation = 0.0 (never reddish!).
    final baseSurf =
        isDarkTheme ? const Color(0xFF101010) : const Color(0xFFE6E6E6);
    final midL = l.clamp(vivid ? 0.30 : 0.22, vivid ? 0.58 : 0.46);
    final p = HSLColor.fromAHSL(1.0, 0.0, 0.0, midL).toColor();
    final s = HSLColor.fromAHSL(
      1.0,
      0.0,
      0.0,
      (midL * 0.72).clamp(0.14, 0.46),
    ).toColor();
    return (primary: p, secondary: s, surface: baseSurf, neutral: true);
  }

  final primary = rawHsl
      .withSaturation(
        rawHsl.saturation.clamp(vivid ? 0.36 : 0.18, vivid ? 0.90 : 0.65),
      )
      .withLightness(
        rawHsl.lightness.clamp(vivid ? 0.30 : 0.16, vivid ? 0.50 : 0.38),
      )
      .toColor();

  if (isColorMode) {
    // Derive secondary lobe strictly from the chosen gradient color — never
    // mix `cs.tertiary` from the primary UI accent!
    final pHsl = HSLColor.fromColor(primary);
    final secondary = pHsl
        .withLightness((pHsl.lightness * 0.74).clamp(0.10, 0.40))
        .withSaturation((pHsl.saturation * 0.88).clamp(0.12, 0.86))
        .toColor();
    return (
      primary: primary,
      secondary: secondary,
      surface: themeSurface.withValues(alpha: 1.0),
      neutral: false,
    );
  }

  final secondary =
      Color.lerp(primary, fallbackTertiary, vivid ? 0.36 : 0.28) ?? primary;
  return (
    primary: primary,
    secondary: secondary,
    surface: themeSurface.withValues(alpha: 1.0),
    neutral: false,
  );
}

Color? _parseHex6(Object? raw) {
  if (raw is! String) return null;
  if (!RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(raw)) return null;
  return Color(0xFF000000 | int.parse(raw.substring(1), radix: 16));
}

class AppGradient {
  const AppGradient({
    this.mode = 'off',
    this.color,
    this.art,
    this.accent,
    this.vivid = false,
  });

  final String mode; // off | color | pinned | track
  final Color? color;
  final String? art;
  final Color? accent;
  /// Rich multi-lobe browser-style gradient + clearer frosted glass panels.
  final bool vivid;

  bool get on =>
      (mode == 'color' && color != null) ||
      ((mode == 'pinned' || mode == 'track') && art != null && art!.startsWith('https://'));

  AppGradient copyWith({
    String? mode,
    Color? color,
    String? art,
    Color? accent,
    bool? vivid,
    bool clearColor = false,
    bool clearArt = false,
    bool clearAccent = false,
  }) =>
      AppGradient(
        mode: mode ?? this.mode,
        color: clearColor ? null : (color ?? this.color),
        art: clearArt ? null : (art ?? this.art),
        accent: clearAccent ? null : (accent ?? this.accent),
        vivid: vivid ?? this.vivid,
      );

  static AppGradient fromJson(Object? raw) {
    if (raw is! Map) return const AppGradient();
    final mode = const ['color', 'pinned', 'track'].contains(raw['mode']) ? raw['mode'] as String : 'off';
    final c = _parseHex6(raw['color']);
    final acc = _parseHex6(raw['accent']);
    final art = raw['art'] is String && (raw['art'] as String).startsWith('https://') ? raw['art'] as String : null;
    final vivid = raw['vivid'] == true;
    return AppGradient(mode: mode, color: c, art: art, accent: acc, vivid: vivid);
  }

  static AppGradient parse(String? s) {
    try {
      return fromJson(jsonDecode(s ?? ''));
    } catch (_) {
      return const AppGradient();
    }
  }

  Map<String, dynamic> toJson() => {
        'mode': mode,
        if (color != null) 'color': colorToHex(color!),
        if (art != null) 'art': art,
        if (accent != null) 'accent': colorToHex(accent!),
        if (vivid) 'vivid': true,
      };

  String encode() => jsonEncode(toJson());
}

final appGradient = ValueNotifier<AppGradient>(const AppGradient());

/// With the gradient on: see-through pages, and tiles/cards as tinted glass with subtle
/// frosted borders so they take the backdrop's colour instead of sitting on it as flat slabs.
/// Sheets, dialogs and menus stay solid opaque.
ThemeData glassTheme(ThemeData base, {bool? vivid}) {
  final cs = base.colorScheme;
  final isVivid = vivid ?? appGradient.value.vivid;
  Color g(Color c, double a) => c.withValues(alpha: a);
  Color solid(Color c) => c.withValues(alpha: 1.0);
  return base.copyWith(
    scaffoldBackgroundColor: Colors.transparent,
    colorScheme: cs.copyWith(
      surfaceContainerLowest: g(cs.surfaceContainerLowest, isVivid ? .30 : .45),
      surfaceContainerLow: g(cs.surfaceContainerLow, isVivid ? .35 : .50),
      surfaceContainer: g(cs.surfaceContainer, isVivid ? .40 : .55),
      surfaceContainerHigh: g(cs.surfaceContainerHigh, isVivid ? .46 : .60),
      surfaceContainerHighest: g(cs.surfaceContainerHighest, isVivid ? .52 : .65),
      primaryContainer: g(cs.primaryContainer, isVivid ? .54 : .62),
      secondaryContainer: g(cs.secondaryContainer, isVivid ? .62 : .72),
      tertiaryContainer: g(cs.tertiaryContainer, isVivid ? .66 : .75),
      outlineVariant: g(cs.outlineVariant, .45),
    ),
    cardTheme: base.cardTheme.copyWith(
      color: g(cs.surfaceContainer, isVivid ? .40 : .55),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(color: Colors.white.withValues(alpha: isVivid ? 0.12 : 0.08)),
      ),
    ),
    appBarTheme: base.appBarTheme.copyWith(backgroundColor: Colors.transparent, surfaceTintColor: Colors.transparent),
    bottomSheetTheme: base.bottomSheetTheme.copyWith(
      backgroundColor: solid(cs.surfaceContainerLow),
      modalBackgroundColor: solid(cs.surfaceContainerLow),
    ),
    dialogTheme: base.dialogTheme.copyWith(backgroundColor: solid(cs.surfaceContainerHigh)),
    popupMenuTheme: base.popupMenuTheme.copyWith(color: solid(cs.surfaceContainer)),
    snackBarTheme: base.snackBarTheme.copyWith(
      backgroundColor: solid(cs.surfaceContainerHighest),
      contentTextStyle: TextStyle(color: cs.onSurface, fontFamily: 'Onest', fontSize: 14, fontWeight: FontWeight.w500),
      actionTextColor: cs.primary,
    ),
    navigationBarTheme: base.navigationBarTheme.copyWith(backgroundColor: g(cs.surfaceContainer, isVivid ? .58 : .72)),
    pageTransitionsTheme: const PageTransitionsTheme(builders: {
      TargetPlatform.windows: FadeForwardsPageTransitionsBuilder(backgroundColor: Colors.transparent),
    }),
  );
}

Future<void> loadAppGradient() async {
  var g = AppGradient.parse(await getSetting(key: gradientKey));
  if (g.mode == 'pinned' && (g.art == null || !g.art!.startsWith('https://'))) {
    final pinArt = await resolvePinnedShowcaseArt();
    if (pinArt != null) g = g.copyWith(art: pinArt);
  }
  appGradient.value = g;
}

/// Clears cached showcase artwork from a `pinned` device gradient on account switch
/// while preserving the user's per-device theme settings (`mode`, `color`, `accent`, `vivid`).
Future<void> clearAccountPinnedGradientArt() async {
  final cur = appGradient.value;
  if (cur.mode != 'pinned' || (cur.art == null || cur.art!.isEmpty)) return;
  final next = cur.copyWith(clearArt: true);
  appGradient.value = next;
  try {
    await setSetting(key: gradientKey, value: next.encode());
  } catch (_) {}
}

/// Builds this device's effective theme payload for `PUT /api/me/theme`, always
/// populating `accent` from [resolveAccentColor] (including [wallpaperSeed] on
/// Android when `themeAccent.value == 'system'`).
Map<String, dynamic>? currentDeviceThemePayload() {
  final g = appGradient.value;
  final accId = themeAccent.value;
  final effectiveAccent = accId == 'system'
      ? (wallpaperSeed ?? g.accent ?? resolveAccentColor('violet'))
      : resolveAccentColor(accId);
  return g.copyWith(accent: effectiveAccent).toJson();
}

Future<void> saveAppGradient(AppGradient g) async {
  final currentAcc = themeAccent.value;
  final withAccent = (g.accent == null && currentAcc != 'system')
      ? g.copyWith(accent: resolveAccentColor(currentAcc))
      : g;
  appGradient.value = withAccent;
  await setSetting(key: gradientKey, value: withAccent.encode());
  if (Api.instance.signedIn) {
    unawaited(
      Api.instance
          .putSessionTheme(currentDeviceThemePayload())
          .catchError((_) => <String, dynamic>{}),
    );
  }
}

/// Keeps local `profile_theme.accent` updated and pushes this device's session theme.
Future<void> syncAccentToProfileTheme(String accentId) async {
  final cur = appGradient.value;
  final next = accentId == 'system'
      ? cur.copyWith(clearAccent: true)
      : cur.copyWith(accent: resolveAccentColor(accentId));
  appGradient.value = next;
  await setSetting(key: gradientKey, value: next.encode());
  if (Api.instance.signedIn) {
    unawaited(
      Api.instance
          .putSessionTheme(currentDeviceThemePayload())
          .catchError((_) => <String, dynamic>{}),
    );
  }
}

/// Resolves the first pinned showcase track's `https://` artwork from local
/// favourites or persisted showcase metadata (`profile_showcase_meta_v1`).
Future<String?> resolvePinnedShowcaseArt() async {
  try {
    final pins = (jsonDecode(await getSetting(key: 'profile_showcase_v1') ?? '[]') as List).whereType<String>().toList();
    if (pins.isEmpty) return null;
    final firstKey = pins.first;
    final likes = await favorites().catchError((_) => const <Track>[]);
    for (final t in likes) {
      if ('${t.source}:${t.id}' == firstKey && (t.artwork?.startsWith('https://') ?? false)) {
        return t.artwork;
      }
    }
    final metaRaw = await getSetting(key: 'profile_showcase_meta_v1');
    if (metaRaw != null && metaRaw.isNotEmpty) {
      final decoded = jsonDecode(metaRaw);
      if (decoded is Map) {
        final entry = decoded[firstKey];
        if (entry is Map) {
          final art = entry['artwork'];
          if (art is String && art.startsWith('https://')) {
            return art;
          }
        }
      }
    }
  } catch (_) {}
  return null;
}

const List<double> _glowStops = [0.0, 0.25, 0.52, 0.78, 1.0];
const List<double> _glowAlphaCurve = [1.0, 0.65, 0.28, 0.06, 0.0];
const List<double> _scrimStops = [0.0, 0.26, 0.54, 0.80, 1.0];
const List<double> _scrimCurve = [0.0, 0.16, 0.56, 0.90, 1.0];

RadialGradient _smoothRadialGlow({
  required Alignment center,
  required double radius,
  required Color color,
  required double opacity,
}) {
  final a = opacity.clamp(0.0, 1.0);
  return RadialGradient(
    center: center,
    radius: radius,
    stops: _glowStops,
    colors: [
      for (final f in _glowAlphaCurve)
        color.withValues(alpha: f == 0.0 ? 0.0 : a * f),
    ],
  );
}

List<Color> _smoothScrimColors(Color surface, double minAlpha, double maxAlpha) =>
    [
      for (final t in _scrimCurve)
        surface.withValues(alpha: minAlpha + (maxAlpha - minAlpha) * t),
    ];

/// Paints the full-screen ambient mesh or cover backdrop behind [child] (matching Desktop Web).
class GradientBackdrop extends StatelessWidget {
  const GradientBackdrop({
    super.key,
    required this.child,
    this.override,
    this.fallbackArt,
  });

  final Widget child;
  final AppGradient? override;
  final String? fallbackArt;

  Widget _buildFor(BuildContext context, AppGradient raw) {
    final effective = (raw.mode == 'pinned' &&
            (raw.art == null || !raw.art!.startsWith('https://')) &&
            fallbackArt != null &&
            fallbackArt!.startsWith('https://'))
        ? raw.copyWith(art: fallbackArt)
        : raw;
    if (override == null) {
      return child;
    }
    if (!effective.on) return child;

    final cs = Theme.of(context).colorScheme;
    final vivid = effective.vivid;
    final isColor = effective.mode == 'color';
    final rawFallback = effective.color ?? effective.accent ?? cs.primary;
    final palette = resolveGradientBackdropPalette(
      rawColor: rawFallback,
      themeSurface: cs.surface,
      vivid: vivid,
      isColorMode: isColor,
      fallbackTertiary: cs.tertiary,
    );
    final surface = palette.surface;
    final fallback = palette.primary;
    final mqSize = MediaQuery.sizeOf(context);
    final isLand = mqSize.width > mqSize.height;
    final inTest = WidgetsBinding.instance.runtimeType.toString().contains('Test');
    final quality = animQuality.value;
    final reducedMotion = quality != AnimationQuality.smooth;
    final animOff = quality == AnimationQuality.off;

    final Widget glow = isColor
        ? Stack(
            key: ValueKey('color:${effective.color?.toARGB32()}:$vivid:$isLand:$quality'),
            fit: StackFit.expand,
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: _smoothRadialGlow(
                    center: isLand
                        ? const Alignment(-0.55, -0.65)
                        : const Alignment(-0.72, -0.58),
                    radius: isLand ? 1.56 : 1.42,
                    color: fallback,
                    opacity: vivid
                        ? (isLand ? 0.74 : 0.70)
                        : (isLand ? 0.48 : 0.44),
                  ),
                ),
              ),
            ],
          )
        : Stack(
            key: ValueKey('art:${effective.art}:$vivid:$isLand:$quality'),
            fit: StackFit.expand,
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: _smoothRadialGlow(
                    center: const Alignment(-0.55, -0.65),
                    radius: 1.48,
                    color: fallback,
                    opacity: vivid ? 0.58 : 0.38,
                  ),
                ),
              ),
              if (!inTest && !animOff)
                Positioned.fill(
                  child: SoftBlurredCover(
                    url: effective.art!,
                    blurSigma: reducedMotion ? 10.0 : (vivid ? 18.0 : 16.0),
                    opacity: vivid ? 0.68 : 0.44,
                  ),
                ),
            ],
          );

    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: IgnorePointer(
            child: Stack(
              fit: StackFit.expand,
              children: [
                ColoredBox(color: surface),
                Positioned.fill(
                  child: glow,
                ),
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: isLand
                          ? RadialGradient(
                              center: const Alignment(-0.55, -0.65),
                              radius: 1.58,
                              colors: _smoothScrimColors(
                                surface,
                                vivid
                                    ? (isColor ? .04 : .08)
                                    : (isColor ? .10 : .14),
                                vivid
                                    ? (isColor ? .44 : .52)
                                    : (isColor ? .62 : .66),
                              ),
                              stops: _scrimStops,
                            )
                          : LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: _smoothScrimColors(
                                surface,
                                vivid
                                    ? (isColor ? .03 : .06)
                                    : (isColor ? .06 : .10),
                                vivid
                                    ? (isColor ? .48 : .54)
                                    : (isColor ? .68 : .72),
                              ),
                              stops: _scrimStops,
                            ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        child,
      ],
    );
  }

  @core.override
  Widget build(BuildContext context) {
    final ov = override;
    return ValueListenableBuilder<AnimationQuality>(
      valueListenable: animQuality,
      builder: (context, _, _) {
        if (ov != null) return _buildFor(context, ov);
        return ValueListenableBuilder<AppGradient>(
          valueListenable: appGradient,
          builder: (context, g, _) => _buildFor(context, g),
        );
      },
    );
  }
}

