// Configurações: M3 Expressive grouped settings with dedicated folder subpages.
import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';

import 'dart:async' show unawaited;

import 'anim_settings.dart';
import 'app_gradient.dart'
    show
        appGradient,
        loadAppGradient,
        saveAppGradient,
        syncAccentToProfileTheme;
import 'color_pipette.dart'
    show
        contrastingOnColor;
import 'i18n.dart';
import 'lava_glass.dart' show LavaGlassPalette;
import 'src/rust/api/core.dart';
import 'src/rust/api/library.dart';
import 'theme.dart'
    show
        PolyThemePreset,
        activePresetAccentOverride,
        customThemePresetId,
        defaultThemePresetId,
        flowDarkPresetId,
        flowLightPresetId,
        harmonizedCompanionHue,
        isFlowSurfacePreset,
        polyThemePresets,
        presetById,
        themeAccent,
        themePreset,
        wallpaperColors,
        wallpaperSeed;

/// «Vibração ao tocar» (default on), persisted in the engine settings.
final hapticsOn = ValueNotifier<bool>(true);

/// «Modo anônimo» (default off): don't record listens, stats or search history.
final incognitoOn = ValueNotifier<bool>(false);

/// Listening cache on (default) / off.
final cacheOn = ValueNotifier<bool>(true);

String _streamKbps = '0';

Future<void> loadSettings() async {
  hapticsOn.value = (await getSetting(key: 'ui_haptics')) != '0';
  try {
    final palette = await DynamicColorPlugin.getCorePalette();
    if (palette != null) wallpaperSeed = Color(palette.primary.get(40));
    wallpaperColors.value = palette != null;
  } catch (_) {}
  final rawAccent = await getSetting(key: 'ui_accent');
  var savedPreset = await getSetting(key: 'ui_theme_preset');
  final flowRolledOut = await getSetting(key: 'flow_theme_rollout_v1');
  final forceFlowRollout = flowRolledOut != '1';
  if (forceFlowRollout) {
    // One-time rollout for both fresh installs and updaters from legacy themes:
    // switch everyone who isn't already on Flow Matrix / Flow Paper onto Flow Matrix
    // so users see the new Flow design immediately. Subsequent manual picks in
    // "All themes" are preserved because `flow_theme_rollout_v1` stays '1'.
    final alreadyFlow = savedPreset != null && isFlowSurfacePreset(savedPreset);
    if (!alreadyFlow) {
      savedPreset = flowDarkPresetId;
      await setSetting(key: 'ui_theme_preset', value: flowDarkPresetId).catchError((_) {});
      final flowAccent = presetById(flowDarkPresetId)!.accentHex;
      await setSetting(key: 'ui_accent', value: flowAccent).catchError((_) {});
    }
    await setSetting(key: 'flow_theme_rollout_v1', value: '1').catchError((_) {});
  }
  if (savedPreset == customThemePresetId) {
    themePreset.value = customThemePresetId;
  } else if (savedPreset != null && presetById(savedPreset) != null) {
    themePreset.value = savedPreset;
  } else {
    themePreset.value = defaultThemePresetId;
  }
  final fallbackAccent =
      presetById(themePreset.value)?.accentHex ?? '#00D2FF';
  final accent = isFlowSurfacePreset(themePreset.value)
      ? fallbackAccent
      : (rawAccent ?? fallbackAccent);
  themeAccent.value =
      accent == 'system' && !wallpaperColors.value ? fallbackAccent : accent;
  await loadAppGradient();
  if (forceFlowRollout &&
      isFlowSurfacePreset(themePreset.value) &&
      (appGradient.value.mode != 'off' || appGradient.value.vivid)) {
    await saveAppGradient(
      appGradient.value.copyWith(mode: 'off', vivid: false),
    ).catchError((_) {});
  }
  await loadAnimQuality();
  await loadLang();
  final inc = await getSetting(key: 'incognito');
  incognitoOn.value = inc == '1';
  cacheOn.value = (await getSetting(key: 'cache_enabled')) != '0';
  try {
    await setCacheEnabled(on_: cacheOn.value);
  } catch (_) {}
  final cl = int.tryParse(await getSetting(key: 'cache_limit_mb') ?? '') ?? 2048;
  try {
    await setCacheLimitMb(mb: BigInt.from(cl));
  } catch (_) {}
  var skRaw = await getSetting(key: 'stream_kbps');
  final migratedV2 = await getSetting(key: 'stream_kbps_migrated_v2');
  if (migratedV2 != '1') {
    // In 1.5.59–1.5.63 the "Alta (320 kbps)" dropdown mistakenly saved '128',
    // capping YouTube below itag 140 (~130 kbps) and dropping to 48 kbps HE-AAC.
    // Upgrade legacy '128' back to '0' (best available) once so affected users
    // recover immediately after updating without touching Settings.
    if (skRaw == '128') {
      skRaw = '0';
      await setSetting(key: 'stream_kbps', value: '0').catchError((_) {});
    }
    await setSetting(key: 'stream_kbps_migrated_v2', value: '1').catchError((_) {});
  }
  _streamKbps = switch (skRaw) {
    '160' || '128' => '160',
    '64' => '64',
    _ => '0',
  };
  final sk = int.tryParse(_streamKbps) ?? 0;
  try {
    await setStreamQuality(maxKbps: sk);
  } catch (_) {}
}

/// A light tick for buttons and taps (when enabled).
void tick() {
  return;
}

/// Minimalist bare monochrome icon for Settings V9 rows (no heavy M3 boxes).
class SettingsIcon extends StatelessWidget {
  const SettingsIcon(this.icon, {super.key});
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? const Color(0xFFF6F6F8) : const Color(0xFF111214);
    return SizedBox(
      width: 24,
      height: 24,
      child: Center(
        child: Icon(
          icon,
          size: 19,
          color: ink.withValues(alpha: isDark ? 0.56 : 0.60),
        ),
      ),
    );
  }
}

/// Crisp 1px architectural hairline divider between settings rows.
Widget settingsDivider(ColorScheme cs) {
  final isDark = cs.brightness == Brightness.dark;
  final ink = isDark ? const Color(0xFFF6F6F8) : const Color(0xFF111214);
  return Divider(
    height: 1,
    thickness: 1,
    color: ink.withValues(alpha: isDark ? 0.09 : 0.11),
  );
}

/// Borderless pure-canvas Settings V9 group with uppercase micro-kicker & hairlines.
class SettingsGroup extends StatelessWidget {
  const SettingsGroup({super.key, required this.title, required this.rows});
  final String title;
  final List<Widget> rows;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? const Color(0xFFF6F6F8) : const Color(0xFF111214);
    final ink3 = ink.withValues(alpha: isDark ? 0.36 : 0.42);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 22, 4, 8),
          child: Text(
            title.toUpperCase(),
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              letterSpacing: 1.35,
              color: ink3,
            ),
          ),
        ),
        Column(children: rows),
      ],
    );
  }
}

/// Curated dark theme preset gallery shared by mobile & desktop Settings.
class ThemePresetPicker extends StatelessWidget {
  const ThemePresetPicker({super.key, this.desktop = false, this.persist = true});

  final bool desktop;
  final bool persist;

  void _selectPreset(PolyThemePreset p) {
    tick();
    themePreset.value = p.id;
    themeAccent.value = p.accentHex;
    final isFlow = p.id == flowDarkPresetId || p.id == flowLightPresetId;
    if (isFlow && (appGradient.value.mode != 'off' || appGradient.value.vivid)) {
      unawaited(
        saveAppGradient(
          appGradient.value.copyWith(mode: 'off', vivid: false),
        ),
      );
    }
    if (persist) {
      setSetting(key: 'ui_theme_preset', value: p.id);
      setSetting(key: 'ui_accent', value: p.accentHex);
      syncAccentToProfileTheme(p.accentHex);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([themePreset, themeAccent]),
      builder: (context, _) {
        final activeId = themePreset.value;
        final activeOverride = activePresetAccentOverride();
        return Padding(
          padding: desktop
              ? EdgeInsets.zero
              : const EdgeInsets.fromLTRB(14, 14, 14, 16),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final w = constraints.maxWidth;
              final cols = desktop ? (w >= 620 ? 3 : 2) : (w >= 460 ? 3 : 2);
              const gap = 10.0;
              final cardW = ((w - gap * (cols - 1)) / cols).clamp(118.0, 280.0);
              return Wrap(
                spacing: gap,
                runSpacing: gap,
                children: [
                  for (final p in polyThemePresets)
                    SizedBox(
                      width: cardW,
                      child: _ThemePresetCard(
                        preset: p,
                        selected: activeId == p.id,
                        accentOverride: activeId == p.id ? activeOverride : null,
                        onTap: () => _selectPreset(p),
                      ),
                    ),
                ],
              );
            },
          ),
        );
      },
    );
  }
}

class _ThemePresetCard extends StatelessWidget {
  const _ThemePresetCard({
    required this.preset,
    required this.selected,
    required this.onTap,
    this.accentOverride,
  });

  final PolyThemePreset preset;
  final bool selected;
  final VoidCallback onTap;
  final Color? accentOverride;

  @override
  Widget build(BuildContext context) {
    final primaryCol = accentOverride ?? preset.primary;
    final onPrimaryCol = accentOverride != null
        ? contrastingOnColor(primaryCol)
        : preset.onPrimary;
    final secondaryCol = accentOverride != null
        ? (preset.special
            ? LavaGlassPalette.accentSecondary(accentOverride)
            : HSLColor.fromAHSL(
                1.0,
                harmonizedCompanionHue(
                  HSVColor.fromColor(accentOverride!).hue,
                  22.0,
                ),
                (HSVColor.fromColor(accentOverride!).saturation * 0.68)
                    .clamp(0.0, 0.80),
                0.72,
              ).toColor())
        : preset.tertiary;
    final borderCol = selected
        ? primaryCol
        : preset.outlineVariant.withValues(alpha: 0.72);
    return Material(
      color: preset.surface,
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: ValueKey('theme_preset_${preset.id}'),
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.all(11),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: borderCol, width: selected ? 2.0 : 1.0),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                      decoration: BoxDecoration(
                        color: primaryCol.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        tr(preset.tag),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                          color: primaryCol,
                        ),
                      ),
                    ),
                  ),
                  if (selected) ...[
                    const SizedBox(width: 4),
                    Icon(Icons.check_circle_rounded, size: 16, color: primaryCol),
                  ],
                ],
              ),
              const SizedBox(height: 8),
              Container(
                height: 36,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                decoration: BoxDecoration(
                  color: preset.special ? null : preset.surfaceContainer,
                  gradient: preset.special
                      ? LinearGradient(
                          begin: Alignment.centerLeft,
                          end: Alignment.centerRight,
                          stops: const [0.0, 0.34, 0.56, 0.78, 1.0],
                          colors: accentOverride != null
                              ? [
                                  const Color(0xFF090A0D),
                                  primaryCol,
                                  LavaGlassPalette.accentBright(accentOverride),
                                  secondaryCol,
                                  const Color(0xFF0A0E16),
                                ]
                              : const [
                                  Color(0xFF090A0D),
                                  Color(0xFFD95820),
                                  Color(0xFFF6D9B6),
                                  Color(0xFF4FA0C4),
                                  Color(0xFF0A0E16),
                                ],
                        )
                      : null,
                  borderRadius: BorderRadius.circular(11),
                  border: Border.all(
                    color: preset.special
                        ? Colors.white.withValues(alpha: 0.16)
                        : preset.outlineVariant.withValues(alpha: 0.65),
                  ),
                ),
                child: Row(
                  children: [
                    _dot(preset.surfaceLow, preset.outlineVariant),
                    const SizedBox(width: 4),
                    _dot(preset.surfaceHigh, preset.outlineVariant),
                    const SizedBox(width: 4),
                    _dot(primaryCol, primaryCol),
                    if (preset.dualAccent || preset.special) ...[
                      const SizedBox(width: 4),
                      _dot(secondaryCol, secondaryCol),
                    ],
                    const Spacer(),
                    Container(
                      width: 20,
                      height: 20,
                      decoration: BoxDecoration(
                        color: preset.special
                            ? const Color(0xFFF3F4F7)
                            : primaryCol,
                        shape: BoxShape.circle,
                      ),
                      alignment: Alignment.center,
                      child: Icon(
                        Icons.play_arrow_rounded,
                        size: 13,
                        color: preset.special
                            ? const Color(0xFF0A0B0E)
                            : onPrimaryCol,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Text(
                preset.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                  color: preset.onSurface,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                tr(preset.subtitle),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  color: preset.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static Widget _dot(Color fill, Color border) => Container(
        width: 11,
        height: 11,
        decoration: BoxDecoration(
          color: fill,
          shape: BoxShape.circle,
          border: Border.all(color: border.withValues(alpha: 0.7), width: 0.8),
        ),
      );
}

