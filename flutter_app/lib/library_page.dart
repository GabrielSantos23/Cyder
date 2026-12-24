// Biblioteca: stats tiles, Playlists / Curtidas switch, playlist grid, playlist screen,
// «Para playlist…» sheet and the sleep timer sheet.
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'poly_liquid_loader.dart' show PolyLiquidLoader;
import 'package:path_provider/path_provider.dart';

import 'api.dart';
import 'art.dart';
import 'artist_page.dart' show downloadsVersion;
import 'color_pipette.dart' show buildColorToolButtons, colorToHex, isHexColorString, parseHexColor;
import 'confirm_dialog.dart';
import 'crop_page.dart';
import 'desktop/desktop_dialogs.dart'
    show showDesktopAddToPlaylistDialog, showDesktopSleepDialog;
import 'desktop/desktop_theme_tokens.dart' show DesktopNavScope;
import 'i18n.dart';
import 'main.dart' show audio, TrackGroup, MiniPlayer, SelectAllButton;
import 'offline_manager.dart';
import 'player_extras.dart' show favoritesVersion, PillSwitch;
import 'poly_settings_controls.dart' show PolySettingsSwitch;
import 'profile_page.dart' show profileVersion;
import 'selection.dart';
import 'settings_page.dart' show SettingsIcon, tick;
import 'shared_playlist_page.dart';
import 'smart_wave.dart' show toggleTrackFavoriteWithWave;
import 'src/rust/api/core.dart';
import 'src/rust/api/library.dart';
import 'theme.dart' show isFlowSurfacePreset;
import 'tile_order.dart';

/// Bumped when playlists change.
final playlistsVersion = ValueNotifier<int>(0);

const _favIconsMap = <String, IconData>{
  'favorite': Icons.favorite_rounded,
  'local_fire_department': Icons.local_fire_department_rounded,
  'star': Icons.star_rounded,
  'auto_awesome': Icons.auto_awesome_rounded,
  'bolt': Icons.bolt_rounded,
  'headphones': Icons.headphones_rounded,
  'album': Icons.album_rounded,
  'diamond': Icons.diamond_rounded,
};

const _favStylePresets = <(String, String, Color, Color, Color)>[
  ('accent', 'Conforme o tema', Color(0x00000000), Color(0x00000000), Color(0x00000000)),
  ('violet', 'Violeta', Color(0xFFC4ABFF), Color(0xFF5835C4), Color(0xFFF6F2FF)),
  ('indigo', 'Índigo', Color(0xFFA5B4FC), Color(0xFF3730A3), Color(0xFFEEF2FF)),
  ('ocean', 'Oceano', Color(0xFF7CC4FF), Color(0xFF1B56B5), Color(0xFFF0F7FF)),
  ('teal', 'Turquesa', Color(0xFF72EFDD), Color(0xFF0F766E), Color(0xFFF0FDFA)),
  ('emerald', 'Esmeralda', Color(0xFF7BE3B7), Color(0xFF136B4A), Color(0xFFEDFFF7)),
  ('lime', 'Lima', Color(0xFFBEF264), Color(0xFF3F6212), Color(0xFFF7FEE7)),
  ('amber', 'Âmbar', Color(0xFFFFC078), Color(0xFFC44D12), Color(0xFFFFF7ED)),
  ('sunset', 'Pôr do sol', Color(0xFFFFB076), Color(0xFFB83B0A), Color(0xFFFFF5EB)),
  ('crimson', 'Rubi', Color(0xFFFF8787), Color(0xFF9E1B28), Color(0xFFFFF2F2)),
  ('rose', 'Rosa', Color(0xFFFF85B3), Color(0xFFB8326A), Color(0xFFFFF5F9)),
  ('obsidian', 'Grafite', Color(0xFFA1A1AA), Color(0xFF27272A), Color(0xFFFAFAFA)),
];

(Color, Color, Color) _resolveFavStyleColors(BuildContext context, String styleKey) {
  for (final s in _favStylePresets) {
    if (s.$1 == styleKey && s.$1 != 'accent') return (s.$3, s.$4, s.$5);
  }
  final custom = parseHexColor(styleKey);
  if (custom != null) {
    final hsl = HSLColor.fromColor(custom);
    final s = hsl.saturation < 0.08 ? hsl.saturation : hsl.saturation.clamp(0.45, 0.92);
    final c1 = HSLColor.fromAHSL(1, hsl.hue, s, (hsl.lightness + 0.2).clamp(0.68, 0.82)).toColor();
    final c2 = HSLColor.fromAHSL(1, (hsl.hue + 8) % 360, s, (hsl.lightness - 0.16).clamp(0.2, 0.42)).toColor();
    final fg = HSLColor.fromAHSL(1, hsl.hue, math.min(0.6, s), 0.96).toColor();
    return (c1, c2, fg);
  }
  final isDark = Theme.of(context).brightness == Brightness.dark;
  if (isDark) {
    return (
      const Color(0xFF1A1A20),
      const Color(0xFF0A0A0D),
      const Color(0xFFF6F6F8),
    );
  }
  return (
    const Color(0xFF202126),
    const Color(0xFF0D0D10),
    const Color(0xFFF4F3EE),
  );
}

Widget favTileCoverWidget(BuildContext context, {double? iconSize}) {
  final tl = TileOrder.instance;
  final custom = tl.favCover;
  if (custom != null && custom.isNotEmpty) {
    return artImage(custom);
  }
  final (c1, c2, fg) = _resolveFavStyleColors(context, tl.favStyle);
  final icon = _favIconsMap[tl.favIcon] ?? Icons.favorite_rounded;
  return LayoutBuilder(builder: (context, c) {
    final sz = iconSize ?? (c.maxWidth.isFinite && c.maxWidth > 0 ? c.maxWidth * 0.42 : 48.0);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [c1, c2],
        ),
      ),
      child: Center(child: Icon(icon, size: sz, color: fg)),
    );
  });
}

Future<String?> _pickAndUploadSquareCover(BuildContext context) async {
  final croppedPath = await pickAndCrop(
    context,
    shape: CropShape.rect,
    aspectRatio: 1.0,
    maxWidth: 512,
    maxHeight: 512,
  );
  if (croppedPath == null) return null;
  try {
    if (Api.instance.signedIn) {
      final bytes = await File(croppedPath).readAsBytes();
      return await Api.instance.uploadCover(bytes);
    }
    final dir = await getApplicationSupportDirectory();
    final dst = '${dir.path}/tile_cover_${DateTime.now().millisecondsSinceEpoch}.jpg';
    await File(croppedPath).copy(dst);
    return Uri.file(dst).toString();
  } finally {
    await cleanupTempCropFile(croppedPath);
  }
}

Future<void> showCustomizeFavoritesSheet(BuildContext context) async {
  await TileOrder.instance.load();
  if (!context.mounted) return;
  final messenger = ScaffoldMessenger.of(context);
  final isFlowOuter = isFlowSurfacePreset();
  final isDarkOuter = Theme.of(context).brightness == Brightness.dark;
  var busy = false;
  await showModalBottomSheet(
    context: context,
    backgroundColor: isFlowOuter
        ? (isDarkOuter ? const Color(0xFF000000) : const Color(0xFFF4F3EE))
        : null,
    showDragHandle: true,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: 540),
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setSheet) {
        final cs = Theme.of(ctx).colorScheme;
        final isFlow = isFlowSurfacePreset();
        final isDark = Theme.of(ctx).brightness == Brightness.dark;
        final flowInk = isDark ? const Color(0xFFFFFFFF) : const Color(0xFF101012);
        final flowInkSoft = flowInk.withValues(alpha: isDark ? 0.56 : 0.60);
        final flowHairline = flowInk.withValues(alpha: isDark ? 0.12 : 0.12);
        final flowHairlineStrong = flowInk.withValues(alpha: isDark ? 0.20 : 0.18);
        final flowPriFg = isDark ? const Color(0xFF050506) : const Color(0xFFFFFFFF);
        final flowSurface = isDark ? const Color(0xFF0A0B0E) : const Color(0xFFFFFFFF);
        final tl = TileOrder.instance;
        final hasImg = tl.favCover != null && tl.favCover!.isNotEmpty;
        final isDefault = !hasImg && tl.favIcon == 'favorite' && tl.favStyle == 'accent';
        void notifyAll() {
          favoritesVersion.value++;
          playlistsVersion.value++;
          profileVersion.value++;
        }

        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tr('Aparência do bloco'),
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: isFlow ? flowInk : null,
                  ),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: isFlow ? flowSurface : cs.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(isFlow ? 16 : 24),
                    border: isFlow ? Border.all(color: flowHairline, width: 1) : null,
                  ),
                  child: Row(children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(isFlow ? 12 : 22),
                      child: SizedBox.square(
                        dimension: 84,
                        child: favTileCoverWidget(ctx, iconSize: 36),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            tr('Curtidas'),
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: isFlow ? flowInk : null,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            tr('Sincronizado entre o celular e o site'),
                            style: TextStyle(
                              fontSize: 12.5,
                              color: isFlow ? flowInkSoft : cs.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Wrap(spacing: 8, runSpacing: 8, children: [
                            FilledButton.tonalIcon(
                              style: isFlow
                                  ? FilledButton.styleFrom(
                                      backgroundColor: flowInk,
                                      foregroundColor: flowPriFg,
                                      elevation: 0,
                                      shape: const StadiumBorder(),
                                      visualDensity: VisualDensity.compact,
                                      padding: const EdgeInsets.symmetric(horizontal: 12),
                                    )
                                  : FilledButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                      padding: const EdgeInsets.symmetric(horizontal: 12),
                                    ),
                              onPressed: busy
                                  ? null
                                  : () async {
                                      setSheet(() => busy = true);
                                      try {
                                        final url = await _pickAndUploadSquareCover(ctx);
                                        if (url != null) {
                                          await tl.setFavVisual(cover: url);
                                          notifyAll();
                                          messenger.showSnackBar(SnackBar(content: Text(tr('Capa atualizada'))));
                                        }
                                      } catch (_) {
                                        messenger.showSnackBar(SnackBar(content: Text(tr('Não foi possível carregar a capa'))));
                                      } finally {
                                        if (ctx.mounted) setSheet(() => busy = false);
                                      }
                                    },
                              icon: busy
                                  ? const SizedBox.square(dimension: 16, child: PolyLiquidLoader(strokeWidth: 2))
                                  : const Icon(Icons.photo_library_rounded, size: 18),
                              label: Text(tr('Carregar da galeria')),
                            ),
                            if (!isDefault)
                              IconButton.filledTonal(
                                style: isFlow
                                    ? IconButton.styleFrom(
                                        backgroundColor: Colors.transparent,
                                        foregroundColor: flowInk,
                                        side: BorderSide(color: flowHairlineStrong, width: 1),
                                        visualDensity: VisualDensity.compact,
                                      )
                                    : null,
                                visualDensity: VisualDensity.compact,
                                tooltip: tr('Redefinir aparência'),
                                onPressed: busy
                                    ? null
                                    : () async {
                                        if (!await showPolyConfirmDialog(
                                          ctx,
                                          title: tr('Redefinir a aparência?'),
                                          message: tr('A capa, o ícone e a paleta do bloco «Curtidas» voltarão ao padrão.'),
                                          isDanger: false,
                                        )) {
                                          return;
                                        }
                                        await tl.resetFavVisual();
                                        notifyAll();
                                        if (ctx.mounted) setSheet(() {});
                                        messenger.showSnackBar(SnackBar(content: Text(tr('Aparência redefinida'))));
                                      },
                                icon: const Icon(Icons.restart_alt_rounded, size: 18),
                              ),
                          ]),
                        ],
                      ),
                    ),
                  ]),
                ),
                const SizedBox(height: 16),
                Text(
                  tr('Ícone').toUpperCase(),
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.8,
                    color: isFlow ? flowInkSoft : cs.primary,
                  ),
                ),
                const SizedBox(height: 8),
                GridView.count(
                  crossAxisCount: 4,
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                  childAspectRatio: 1.55,
                  children: [
                    for (final e in _favIconsMap.entries)
                      Builder(builder: (_) {
                        final on = !hasImg && tl.favIcon == e.key;
                        return Material(
                          color: isFlow
                              ? (on ? flowInk : flowSurface)
                              : (on ? cs.primaryContainer : cs.surfaceContainerHigh),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(isFlow ? 12 : 16),
                            side: isFlow
                                ? BorderSide(color: on ? flowInk : flowHairline, width: 1)
                                : BorderSide.none,
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: () async {
                              tick();
                              await tl.setFavVisual(icon: e.key, clearCover: true);
                              notifyAll();
                              if (ctx.mounted) setSheet(() {});
                            },
                            child: Center(
                              child: Icon(
                                e.value,
                                size: 24,
                                color: isFlow
                                    ? (on ? flowPriFg : flowInkSoft)
                                    : (on ? cs.onPrimaryContainer : cs.onSurfaceVariant),
                              ),
                            ),
                          ),
                        );
                      }),
                  ],
                ),
                const SizedBox(height: 16),
                Builder(builder: (_) {
                  final customHex = !hasImg && isHexColorString(tl.favStyle);
                  final seedColor = parseHexColor(tl.favStyle) ?? _resolveFavStyleColors(ctx, tl.favStyle).$1;
                  return Row(
                    children: [
                      Expanded(
                        child: Row(
                          children: [
                            Text(
                              tr('Paleta').toUpperCase(),
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.8,
                                color: isFlow ? flowInkSoft : cs.primary,
                              ),
                            ),
                            if (customHex) ...[
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                decoration: BoxDecoration(
                                  color: isFlow ? flowSurface : cs.primaryContainer,
                                  borderRadius: BorderRadius.circular(8),
                                  border: isFlow ? Border.all(color: flowHairlineStrong, width: 1) : null,
                                ),
                                child: Text(
                                  tl.favStyle.toUpperCase(),
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w700,
                                    color: isFlow ? flowInk : cs.onPrimaryContainer,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      for (final (idx, tool) in buildColorToolButtons(
                        context: ctx,
                        currentColor: seedColor,
                        isCustomSelected: customHex,
                        size: 34,
                        onColorPicked: (picked) async {
                          tick();
                          await tl.setFavVisual(style: colorToHex(picked), clearCover: true);
                          notifyAll();
                          if (ctx.mounted) setSheet(() {});
                        },
                      ).indexed) ...[
                        if (idx > 0) const SizedBox(width: 8),
                        tool,
                      ],
                    ],
                  );
                }),
                const SizedBox(height: 8),
                GridView.count(
                  crossAxisCount: 2,
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                  childAspectRatio: 3.4,
                  children: [
                    for (final s in _favStylePresets)
                      Builder(builder: (_) {
                        final on = !hasImg && tl.favStyle == s.$1;
                        final (c1, c2, _) = _resolveFavStyleColors(ctx, s.$1);
                        return Material(
                          color: isFlow
                              ? (on ? flowInk : flowSurface)
                              : (on ? cs.primaryContainer : cs.surfaceContainerHigh),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(isFlow ? 12 : 14),
                            side: isFlow
                                ? BorderSide(color: on ? flowInk : flowHairline, width: 1)
                                : BorderSide.none,
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: () async {
                              tick();
                              await tl.setFavVisual(style: s.$1, clearCover: true);
                              notifyAll();
                              if (ctx.mounted) setSheet(() {});
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 12),
                              child: Row(children: [
                                Container(
                                  width: 20,
                                  height: 20,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    gradient: LinearGradient(colors: [c1, c2], begin: Alignment.topLeft, end: Alignment.bottomRight),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    tr(s.$2),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: isFlow
                                          ? (on ? flowPriFg : flowInk)
                                          : (on ? cs.onPrimaryContainer : cs.onSurface),
                                    ),
                                  ),
                                ),
                              ]),
                            ),
                          ),
                        );
                      }),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

Future<void> showCustomizePlaylistCoverSheet(BuildContext context, PlaylistInfo p) async {
  await TileOrder.instance.load();
  if (!context.mounted) return;
  final messenger = ScaffoldMessenger.of(context);
  final tl = TileOrder.instance;
  final hasCustom = tl.playlistCover(p.id) != null;
  final isFlowOuter = isFlowSurfacePreset();
  final isDarkOuter = Theme.of(context).brightness == Brightness.dark;
  final choice = await showModalBottomSheet<String>(
    context: context,
    backgroundColor: isFlowOuter
        ? (isDarkOuter ? const Color(0xFF000000) : const Color(0xFFF4F3EE))
        : null,
    showDragHandle: true,
    constraints: const BoxConstraints(maxWidth: 480),
    builder: (ctx) {
      final isFlow = isFlowSurfacePreset();
      final isDark = Theme.of(ctx).brightness == Brightness.dark;
      final ink = isFlow ? (isDark ? const Color(0xFFFFFFFF) : const Color(0xFF101012)) : null;
      final sub = isFlow ? ink!.withValues(alpha: 0.56) : null;
      return SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            tileColor: Colors.transparent,
            leading: Icon(Icons.photo_library_rounded, color: ink),
            title: Text(tr('Carregar da galeria'), style: ink != null ? TextStyle(color: ink) : null),
            subtitle: Text(
              tr('Sincronizado entre o celular e o site'),
              style: sub != null ? TextStyle(color: sub) : null,
            ),
            onTap: () => Navigator.pop(ctx, 'pick'),
          ),
          if (hasCustom)
            ListTile(
              tileColor: Colors.transparent,
              leading: Icon(Icons.delete_outline_rounded, color: ink),
              title: Text(tr('Redefinir capa'), style: ink != null ? TextStyle(color: ink) : null),
              onTap: () => Navigator.pop(ctx, 'reset'),
            ),
        ]),
      );
    },
  );
  if (choice == null || !context.mounted) return;
  if (choice == 'reset') {
    if (!await showPolyConfirmDialog(
      context,
      title: tr('Redefinir a capa?'),
      message: tr('A capa personalizada da playlist «{n}» será excluída.').replaceAll('{n}', p.name),
    )) {
      return;
    }
    await tl.setPlaylistCover(p.id, null);
    playlistsVersion.value++;
    profileVersion.value++;
    messenger.showSnackBar(SnackBar(content: Text(tr('Capa redefinida'))));
    return;
  }
  try {
    final url = await _pickAndUploadSquareCover(context);
    if (url != null) {
      await tl.setPlaylistCover(p.id, url);
      playlistsVersion.value++;
      profileVersion.value++;
      messenger.showSnackBar(SnackBar(content: Text(tr('Capa atualizada'))));
    }
  } catch (_) {
    messenger.showSnackBar(SnackBar(content: Text(tr('Não foi possível carregar a capa'))));
  }
}

bool trackMatchesQuery(Track t, String rawQuery) {
  final q = rawQuery.trim().toLowerCase();
  if (q.isEmpty) return true;
  return t.title.toLowerCase().contains(q) || t.artist.toLowerCase().contains(q);
}

/// Compact M3 stadium filter pill (kept exported for SharedPlaylistPage & sheets).
class PlaylistSearchPill extends StatelessWidget {
  const PlaylistSearchPill({
    super.key,
    required this.controller,
    required this.hint,
    required this.onChanged,
    this.autofocus = true,
  });

  final TextEditingController controller;
  final String hint;
  final ValueChanged<String> onChanged;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isFlow = isFlowSurfacePreset();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final flowInk = isDark ? const Color(0xFFFFFFFF) : const Color(0xFF101012);
    final flowBorder = flowInk.withValues(alpha: isDark ? 0.14 : 0.13);
    final flowFill = isDark ? Colors.white.withValues(alpha: 0.036) : Colors.white;
    final radius = BorderRadius.all(Radius.circular(isFlow ? 12 : 22));
    return SizedBox(
      height: 44,
      child: ValueListenableBuilder<TextEditingValue>(
        valueListenable: controller,
        builder: (context, val, _) => TextField(
          controller: controller,
          autofocus: autofocus,
          onChanged: onChanged,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: isFlow ? flowInk : null,
          ),
          decoration: InputDecoration(
            hintText: hint,
            hintStyle: TextStyle(
              fontSize: 14,
              color: isFlow ? flowInk.withValues(alpha: 0.42) : cs.onSurfaceVariant,
            ),
            filled: true,
            fillColor: isFlow ? flowFill : cs.surfaceContainerHigh,
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            prefixIcon: Icon(
              Icons.search_rounded,
              size: 20,
              color: isFlow ? flowInk.withValues(alpha: 0.46) : cs.onSurfaceVariant,
            ),
            prefixIconConstraints: const BoxConstraints(minWidth: 40, minHeight: 44),
            suffixIcon: val.text.isEmpty
                ? null
                : IconButton(
                    visualDensity: VisualDensity.compact,
                    iconSize: 18,
                    icon: Icon(
                      Icons.close_rounded,
                      color: isFlow ? flowInk.withValues(alpha: 0.54) : cs.onSurfaceVariant,
                    ),
                    onPressed: () {
                      controller.clear();
                      onChanged('');
                    },
                  ),
            border: OutlineInputBorder(
              borderRadius: radius,
              borderSide: isFlow ? BorderSide(color: flowBorder, width: 1) : BorderSide.none,
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: radius,
              borderSide: isFlow ? BorderSide(color: flowBorder, width: 1) : BorderSide.none,
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: radius,
              borderSide: isFlow
                  ? BorderSide(color: flowInk.withValues(alpha: 0.34), width: 1.2)
                  : BorderSide.none,
            ),
          ),
        ),
      ),
    );
  }
}

/// Round action buttons next to a list header — all the same size, scaled on narrow screens.
ButtonStyle _roundBtnFor(BuildContext context) {
  final w = MediaQuery.sizeOf(context).width;
  final s = w < 325 ? 38.0 : (w < 375 ? 42.0 : 48.0);
  return IconButton.styleFrom(
    fixedSize: Size.square(s),
    minimumSize: Size.square(s),
    padding: EdgeInsets.zero,
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    iconSize: s <= 38 ? 19 : 22,
  );
}

/// «Todas as faixas 142» with round actions on the right.
class _ListHeader extends StatelessWidget {
  const _ListHeader({required this.title, required this.count, this.actions = const []});
  final String title;
  final int count;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final compact = MediaQuery.sizeOf(context).width < 340;
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Row(children: [
        Expanded(
          child: Text.rich(
            TextSpan(children: [
              TextSpan(text: title, style: t.textTheme.titleLarge),
              TextSpan(text: '  $count', style: t.textTheme.titleSmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
            ]),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        for (final a in actions) Padding(padding: EdgeInsets.only(left: compact ? 6 : 8), child: a),
      ]),
    );
  }
}

String tracksWord(int n) {
  return '$n ${plural(n, 'faixa', 'faixas', 'track', 'tracks')}';
}

bool _trackMatchesQueryLower(Track t, String qLower) {
  return t.title.toLowerCase().contains(qLower) || t.artist.toLowerCase().contains(qLower);
}

class _InlineM3SearchBar extends StatelessWidget {
  const _InlineM3SearchBar({
    required this.controller,
    required this.focusNode,
    required this.hint,
    required this.onChanged,
    required this.onClose,
    this.compact = false,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String hint;
  final ValueChanged<String> onChanged;
  final VoidCallback onClose;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isFlow = isFlowSurfacePreset();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final flowInk = isDark ? const Color(0xFFFFFFFF) : const Color(0xFF101012);
    return Container(
      constraints: BoxConstraints(minHeight: compact ? 40 : 46),
      decoration: BoxDecoration(
        color: isFlow
            ? (isDark ? Colors.white.withValues(alpha: 0.036) : Colors.white)
            : cs.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(isFlow ? 12 : 24),
        border: isFlow
            ? Border.all(
                color: flowInk.withValues(alpha: isDark ? 0.14 : 0.13),
                width: 1,
              )
            : null,
      ),
      alignment: Alignment.center,
      child: TextField(
        controller: controller,
        focusNode: focusNode,
        onChanged: onChanged,
        textInputAction: TextInputAction.search,
        style: TextStyle(fontSize: compact ? 14 : 15, color: isFlow ? flowInk : null),
        decoration: InputDecoration(
          isDense: true,
          hintText: hint,
          hintStyle: TextStyle(
            fontSize: compact ? 14 : 15,
            color: isFlow ? flowInk.withValues(alpha: 0.42) : cs.onSurfaceVariant,
          ),
          prefixIcon: Icon(
            Icons.search_rounded,
            size: 20,
            color: isFlow ? flowInk.withValues(alpha: 0.48) : cs.onSurfaceVariant,
          ),
          prefixIconConstraints: const BoxConstraints(minWidth: 42, minHeight: 38),
          suffixIcon: IconButton(
            tooltip: tr('Fechar busca'),
            visualDensity: VisualDensity.compact,
            icon: Icon(
              Icons.close_rounded,
              size: 20,
              color: isFlow ? flowInk.withValues(alpha: 0.56) : cs.onSurfaceVariant,
            ),
            onPressed: onClose,
          ),
          border: InputBorder.none,
          contentPadding: EdgeInsets.symmetric(vertical: compact ? 9 : 12),
        ),
      ),
    );
  }
}

class _BatchOfflineButton extends StatefulWidget {
  const _BatchOfflineButton({
    super.key,
    required this.targetId,
    required this.label,
    required this.tracks,
    required this.style,
  });

  final String targetId;
  final String label;
  final List<Track> tracks;
  final ButtonStyle? style;

  @override
  State<_BatchOfflineButton> createState() => _BatchOfflineButtonState();
}

class _BatchOfflineButtonState extends State<_BatchOfflineButton> {
  bool _allDone = false;

  @override
  void initState() {
    super.initState();
    downloadsVersion.addListener(_recheck);
    _recheck();
  }

  @override
  void didUpdateWidget(covariant _BatchOfflineButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.targetId != widget.targetId || oldWidget.tracks.length != widget.tracks.length) {
      _recheck();
    }
  }

  @override
  void dispose() {
    downloadsVersion.removeListener(_recheck);
    super.dispose();
  }

  Future<void> _recheck() async {
    try {
      final ok = await OfflineManager.instance.areAllDownloaded(widget.tracks);
      if (mounted && ok != _allDone) setState(() => _allDone = ok);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final remote = [for (final t in widget.tracks) if (t.source != 'local') t];
    if (remote.isEmpty) return const SizedBox.shrink();
    final cs = Theme.of(context).colorScheme;
    final isFlow = isFlowSurfacePreset();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final flowInk = isDark ? const Color(0xFFFFFFFF) : const Color(0xFF101012);
    return ValueListenableBuilder<BatchDownloadState?>(
      valueListenable: OfflineManager.instance.batch,
      builder: (context, batch, _) {
        final active = batch != null && batch.targetId == widget.targetId;
        if (active) {
          final activeIcon = Stack(
            alignment: Alignment.center,
            children: [
              SizedBox.square(
                dimension: 22,
                child: PolyLiquidLoader(
                  value: batch.progress > 0 ? batch.progress : null,
                  strokeWidth: 2.2,
                ),
              ),
              const Icon(Icons.close_rounded, size: 12),
            ],
          );
          final cancelTip = '${tr('Cancelar download')} (${batch.done + batch.failed}/${batch.total})';
          void onCancel() {
            tick();
            OfflineManager.instance.cancelBatch();
          }
          if (isFlow) {
            return IconButton(
              style: widget.style,
              tooltip: cancelTip,
              onPressed: onCancel,
              icon: activeIcon,
            );
          }
          return IconButton.filledTonal(
            style: widget.style,
            tooltip: cancelTip,
            onPressed: onCancel,
            icon: activeIcon,
          );
        }
        final dlIcon = Icon(
          _allDone ? Icons.download_done_rounded : Icons.download_rounded,
          color: _allDone ? (isFlow ? flowInk : cs.primary) : null,
        );
        final dlTip = _allDone ? tr('Remover do offline') : tr('Baixar tudo para offline');
        Future<void> onPress() async {
          tick();
          if (_allDone) {
            if (!await showPolyConfirmDialog(
              context,
              title: tr('Remover os downloads?'),
              message: tr('As faixas de «{n}» continuarão na biblioteca, mas não tocarão sem internet.').replaceAll('{n}', widget.label),
            )) {
              return;
            }
            await OfflineManager.instance.removeDownloads(remote);
            if (mounted) setState(() => _allDone = false);
            return;
          }
          await OfflineManager.instance.downloadBatch(
            context,
            targetId: widget.targetId,
            label: widget.label,
            tracks: remote,
          );
        }
        if (isFlow) {
          return IconButton(
            style: widget.style,
            tooltip: dlTip,
            onPressed: onPress,
            icon: dlIcon,
          );
        }
        return IconButton.filledTonal(
          style: widget.style,
          tooltip: dlTip,
          onPressed: onPress,
          icon: dlIcon,
        );
      },
    );
  }
}

Future<void> _showFavoritesMenuSheet(
  BuildContext context, {
  required int trackCount,
}) async {
  tick();
  final messenger = ScaffoldMessenger.maybeOf(context);
  final order = TileOrder.instance;
  final isFlowOuter = isFlowSurfacePreset();
  final isDarkOuter = Theme.of(context).brightness == Brightness.dark;
  await showModalBottomSheet<void>(
    context: context,
    backgroundColor: isFlowOuter
        ? (isDarkOuter ? const Color(0xFF000000) : const Color(0xFFF4F3EE))
        : null,
    showDragHandle: true,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: 520),
    builder: (ctx) {
      final isFlow = isFlowSurfacePreset();
      final isDark = Theme.of(ctx).brightness == Brightness.dark;
      final cs = Theme.of(ctx).colorScheme;
      final ink = isFlow ? (isDark ? const Color(0xFFFFFFFF) : const Color(0xFF101012)) : cs.onSurface;
      final subColor = isFlow ? ink.withValues(alpha: 0.54) : cs.onSurfaceVariant;
      final pinned = order.isPinned(favTileId);
      return SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                child: Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: SizedBox.square(
                        dimension: 48,
                        child: favTileCoverWidget(ctx, iconSize: 22),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            tr('Curtidas'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: ink),
                          ),
                          Text(
                            tracksWord(trackCount),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12.5, color: subColor),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              ValueListenableBuilder<bool>(
                  valueListenable: OfflineManager.instance.autoOfflineFavs,
                  builder: (_, enabled, _) => ListTile(
                    key: const ValueKey('favorites_menu_auto_download_tile'),
                    tileColor: Colors.transparent,
                    leading: Icon(
                      enabled ? Icons.download_done_rounded : Icons.download_for_offline_outlined,
                      color: enabled ? (isFlow ? ink : cs.primary) : ink,
                    ),
                    title: Text(
                      tr('Download automático das curtidas'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: ink, fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      tr('Baixar faixas ao adicionar às Curtidas'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: subColor),
                    ),
                    trailing: PolySettingsSwitch(
                      key: const ValueKey('favorites_menu_auto_download_switch'),
                      value: enabled,
                      onChanged: (v) {
                        tick();
                        unawaited(OfflineManager.instance.setAutoOfflineFavs(v));
                      },
                    ),
                    onTap: () {
                      tick();
                      unawaited(OfflineManager.instance.setAutoOfflineFavs(!enabled));
                    },
                  ),
                ),
              ListTile(
                key: const ValueKey('favorites_menu_customize_tile'),
                tileColor: Colors.transparent,
                leading: Icon(Icons.palette_outlined, color: ink),
                title: Text(
                  tr('Aparência do bloco'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: ink),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  showCustomizeFavoritesSheet(context);
                },
              ),
              ListTile(
                key: const ValueKey('favorites_menu_pin_tile'),
                tileColor: Colors.transparent,
                leading: Icon(
                  pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
                  color: pinned ? (isFlow ? ink : cs.primary) : ink,
                ),
                title: Text(
                  pinned ? tr('Desafixar') : tr('Fixar'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: ink),
                ),
                onTap: () async {
                  Navigator.pop(ctx);
                  await order.togglePin(favTileId);
                  playlistsVersion.value++;
                  messenger?.showSnackBar(
                    SnackBar(
                      content: Text(
                        order.isPinned(favTileId)
                            ? tr('Bloco fixado no lugar')
                            : tr('Bloco desafixado'),
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      );
    },
  );
}

/// Liked tracks — the «Curtidas» tile among the playlists (appears with the first like).
class FavoritesPage extends StatefulWidget {
  const FavoritesPage({super.key, this.favoritesLoader});

  /// Optional test hook to inject favorites without Rust FFI initialization.
  final Future<List<Track>> Function()? favoritesLoader;

  @override
  State<FavoritesPage> createState() => _FavoritesPageState();
}

class _FavoritesPageState extends State<FavoritesPage> {
  static List<Track> _cachedFavs = const [];
  bool _searching = false;
  String _query = '';
  final _searchCtrl = TextEditingController();
  final _searchFocus = FocusNode();
  late List<Track> _favs = widget.favoritesLoader != null ? const [] : _cachedFavs;
  late bool _loaded = widget.favoritesLoader == null && _cachedFavs.isNotEmpty;
  Timer? _debounce;
  bool _loading = false;
  bool _pendingReload = false;

  void _onFavsChanged() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 90), _loadFavs);
  }

  Future<void> _loadFavs() async {
    if (_loading) {
      _pendingReload = true;
      return;
    }
    _loading = true;
    _pendingReload = false;
    try {
      final list = await (widget.favoritesLoader != null ? widget.favoritesLoader!() : favorites());
      if (widget.favoritesLoader == null) _cachedFavs = list;
      if (mounted) {
        setState(() {
          _favs = list;
          _loaded = true;
        });
      }
    } catch (_) {
      if (mounted && !_loaded) setState(() => _loaded = true);
    } finally {
      _loading = false;
      if (_pendingReload && mounted) {
        _pendingReload = false;
        unawaited(_loadFavs());
      }
    }
  }

  @override
  void initState() {
    super.initState();
    favoritesVersion.addListener(_onFavsChanged);
    _loadFavs();
    if (widget.favoritesLoader == null && TileOrder.instance.order.isEmpty) {
      TileOrder.instance.load().then((_) {
        if (mounted) setState(() {});
      }).catchError((_) {});
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    favoritesVersion.removeListener(_onFavsChanged);
    _searchCtrl.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  List<Track> _visibleTracks() {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return _favs;
    return [for (final t in _favs) if (_trackMatchesQueryLower(t, q)) t];
  }

  void _toggleSearch() {
    tick();
    setState(() {
      _searching = !_searching;
      if (!_searching) {
        _query = '';
        _searchCtrl.clear();
      }
    });
    if (_searching) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _searchFocus.requestFocus();
      });
    } else {
      _searchFocus.unfocus();
    }
  }

  void _closeSearch() {
    if (!_searching && _query.isEmpty) return;
    setState(() {
      _searching = false;
      _query = '';
      _searchCtrl.clear();
    });
    _searchFocus.unfocus();
  }

  @override
  Widget build(BuildContext context) => WithSelection(builder: _page, allTracks: _visibleTracks, floating: false);

  Widget _page(BuildContext context, TrackSelection sel) {
    final t = Theme.of(context);
    final isFlow = isFlowSurfacePreset();
    final isDark = t.brightness == Brightness.dark;
    final flowBg = isDark ? const Color(0xFF000000) : const Color(0xFFF4F3EE);
    final flowInk = isDark ? const Color(0xFFFFFFFF) : const Color(0xFF101012);
    final mq = MediaQuery.of(context);
    final w = mq.size.width;
    final h = mq.size.height;
    final coverD = h < 500 ? 112.0 : (h < 640 || w < 340 ? 152.0 : 200.0);
    final hPad = w < 340 ? 12.0 : 16.0;
    final appBarBtnStyle = w < 350 ? IconButton.styleFrom(visualDensity: VisualDensity.compact, tapTargetSize: MaterialTapTargetSize.shrinkWrap) : null;
    final hasFilter = _searching && _query.trim().isNotEmpty;
    return Scaffold(
      backgroundColor: isFlow ? flowBg : null,
      bottomNavigationBar: sel.active
          ? SelectionBar(
              selection: sel,
              onRemove: (ts) async {
                for (final x in ts) {
                  await toggleTrackFavoriteWithWave(x);
                }
                favoritesVersion.value++;
              },
            )
          : const SafeArea(top: false, child: Column(mainAxisSize: MainAxisSize.min, children: [MiniPlayer()])),
      appBar: AppBar(
        backgroundColor: isFlow ? flowBg : null,
        surfaceTintColor: isFlow ? Colors.transparent : null,
        scrolledUnderElevation: isFlow ? 0 : null,
        actions: [
        IconButton(
          style: appBarBtnStyle,
          isSelected: _searching,
          tooltip: tr('Buscar na playlist'),
          icon: const Icon(Icons.search_rounded),
          onPressed: _toggleSearch,
        ),
        SelectAllButton(selection: sel),
        IconButton(
          key: const ValueKey('favorites_more_btn'),
          style: appBarBtnStyle,
          tooltip: tr('Mais'),
          icon: const Icon(Icons.more_vert_rounded),
          onPressed: () => _showFavoritesMenuSheet(context, trackCount: _favs.length),
        ),
      ]),
      body: Builder(
        builder: (context) {
          final content = Column(
            children: [
              if (_searching)
                Padding(
                  padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 8),
                  child: _InlineM3SearchBar(
                    controller: _searchCtrl,
                    focusNode: _searchFocus,
                    hint: tr('Buscar nas curtidas…'),
                    compact: h < 460,
                    onChanged: (v) => setState(() => _query = v),
                    onClose: _closeSearch,
                  ),
                ),
              Expanded(
                child: CustomScrollView(
                  scrollCacheExtent: const ScrollCacheExtent.pixels(450.0),
                  slivers: [
                    if (!hasFilter)
                      SliverPadding(
                        padding: EdgeInsets.symmetric(horizontal: hPad),
                        sliver: SliverList.list(
                          children: [
                            Center(
                              child: GestureDetector(
                                onTap: () => showCustomizeFavoritesSheet(context),
                                child: Container(
                                  decoration: isFlow
                                      ? BoxDecoration(
                                          borderRadius: BorderRadius.circular(14),
                                          border: Border.all(
                                            color: flowInk.withValues(alpha: 0.16),
                                            width: 1,
                                          ),
                                        )
                                      : null,
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(
                                      isFlow ? 13 : (coverD < 140 ? 24 : 32),
                                    ),
                                    child: SizedBox.square(
                                      dimension: coverD,
                                      child: Stack(fit: StackFit.expand, children: [
                                        favTileCoverWidget(context, iconSize: coverD * 0.4),
                                        Positioned(
                                          right: 10,
                                          bottom: 10,
                                          child: CircleAvatar(
                                            radius: 17,
                                            backgroundColor: Colors.black.withValues(alpha: 0.55),
                                            child: const Icon(Icons.palette_outlined, size: 17, color: Colors.white),
                                          ),
                                        ),
                                      ]),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 16),
                            Text(
                              tr('Curtidas'),
                              textAlign: TextAlign.center,
                              style: isFlow
                                  ? TextStyle(
                                      fontSize: 26,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: -0.75,
                                      color: flowInk,
                                    )
                                  : t.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800),
                            ),
                            const SizedBox(height: 16),
                          ],
                        ),
                      ),
                    ..._listSlivers(sel, hPad),
                  ],
                ),
              ),
            ],
          );
          if (w >= 680) {
            return Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 680), child: content),
            );
          }
          return content;
        },
      ),
    );
  }

  List<Widget> _listSlivers(TrackSelection sel, double hPad) {
    if (!_loaded) return const [];
    final list = _favs;
    if (list.isEmpty) {
      return [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 32),
          sliver: SliverToBoxAdapter(child: _Empty(tr('Toque em ♥ no player — a faixa aparece aqui.'))),
        ),
      ];
    }
    final q = _query.trim().toLowerCase();
    final pairs = <(int, Track)>[
      for (var i = 0; i < list.length; i++)
        if (q.isEmpty || _trackMatchesQueryLower(list[i], q)) (i, list[i]),
    ];
    if (pairs.isEmpty) {
      return [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 32),
          sliver: SliverToBoxAdapter(child: _Empty(tr('Nada encontrado'))),
        ),
      ];
    }
    final filtered = [for (final pair in pairs) pair.$2];
    final btnStyle = _roundBtnFor(context);
    final isFlow = isFlowSurfacePreset();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final flowInk = isDark ? const Color(0xFFFFFFFF) : const Color(0xFF101012);
    final flowPriFg = isDark ? const Color(0xFF050506) : const Color(0xFFFFFFFF);
    final flowHairlineStrong = flowInk.withValues(alpha: isDark ? 0.20 : 0.18);
    final flowPrimaryBtnStyle = btnStyle.copyWith(
      backgroundColor: WidgetStatePropertyAll(flowInk),
      foregroundColor: WidgetStatePropertyAll(flowPriFg),
    );
    final flowGhostBtnStyle = btnStyle.copyWith(
      backgroundColor: const WidgetStatePropertyAll(Colors.transparent),
      foregroundColor: WidgetStatePropertyAll(flowInk),
      side: WidgetStatePropertyAll(BorderSide(color: flowHairlineStrong, width: 1)),
    );
    return [
      SliverPadding(
        padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 12),
        sliver: SliverToBoxAdapter(
          child: _ListHeader(
            title: tr('Curtidas'),
            count: pairs.length,
            actions: [
              _BatchOfflineButton(
                key: const ValueKey('favorites_download_all_btn'),
                targetId: favTileId,
                label: tr('Curtidas'),
                tracks: list,
                style: isFlow ? flowGhostBtnStyle : btnStyle,
              ),
              if (isFlow)
                IconButton.filled(
                  key: const ValueKey('favorites_play_btn'),
                  style: flowPrimaryBtnStyle,
                  tooltip: tr('Ouvir'),
                  onPressed: () => audio.playList(list, pairs.first.$1, shuffle: false),
                  icon: const Icon(Icons.play_arrow_rounded),
                )
              else
                IconButton.filledTonal(
                  key: const ValueKey('favorites_play_btn'),
                  style: btnStyle,
                  tooltip: tr('Ouvir'),
                  onPressed: () => audio.playList(list, pairs.first.$1, shuffle: false),
                  icon: const Icon(Icons.play_arrow_rounded),
                ),
              if (isFlow)
                IconButton(
                  key: const ValueKey('favorites_shuffle_btn'),
                  style: flowGhostBtnStyle,
                  tooltip: tr('Embaralhar'),
                  onPressed: () => audio.playList(list, 0, shuffle: true),
                  icon: const Icon(Icons.shuffle_rounded),
                )
              else
                IconButton.filled(
                  key: const ValueKey('favorites_shuffle_btn'),
                  style: btnStyle,
                  tooltip: tr('Embaralhar'),
                  onPressed: () => audio.playList(list, 0, shuffle: true),
                  icon: const Icon(Icons.shuffle_rounded),
                ),
            ],
          ),
        ),
      ),
      SliverPadding(
        padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 32),
        sliver: TrackGroup(
          sliver: true,
          tracks: filtered,
          selection: sel,
          onPlay: (fi) => audio.playList(list, pairs[fi].$1),
          removeLabel: tr('Remover das curtidas'),
          onRemove: (fi) async {
            final target = list[pairs[fi].$1];
            if (!await showPolyConfirmDialog(
              context,
              title: tr('Remover a faixa?'),
              message: tr('Remover «{t}» das curtidas?').replaceAll('{t}', target.title),
            )) {
              return;
            }
            await toggleTrackFavoriteWithWave(target);
            favoritesVersion.value++;
          },
          onReorder: q.isNotEmpty
              ? null
              : (newList) async {
                  await reorderFavorites(tracks: newList);
                  favoritesVersion.value++;
                },
        ),
      ),
    ];
  }
}

/// Latest playlists snapshot for synchronous access (e.g. «select all»).
List<PlaylistInfo>? playlistsSync;

/// Playlist tiles: hold one to drag it around like an app icon; pinned tiles stay put,
/// the others move to the front when they get a new track.
Widget playlistCoverWidget(BuildContext context, PlaylistInfo p, {double? emptyIconSize}) {
  final custom = TileOrder.instance.playlistCover(p.id);
  if (custom != null && custom.isNotEmpty) {
    return artImage(custom);
  }
  final arts = <String>[];
  for (final t in p.tracks) {
    final a = t.artwork;
    if (a != null && a.isNotEmpty && !arts.contains(a)) {
      arts.add(a);
      if (arts.length == 4) break;
    }
  }
  if (arts.length >= 4) {
    return Column(
      children: [
        Expanded(
          child: Row(
            children: [
              Expanded(child: SizedBox.expand(child: artImage(arts[0]))),
              Expanded(child: SizedBox.expand(child: artImage(arts[1]))),
            ],
          ),
        ),
        Expanded(
          child: Row(
            children: [
              Expanded(child: SizedBox.expand(child: artImage(arts[2]))),
              Expanded(child: SizedBox.expand(child: artImage(arts[3]))),
            ],
          ),
        ),
      ],
    );
  }
  if (arts.isNotEmpty) {
    return artImage(arts.first);
  }
  final isDark = Theme.of(context).brightness == Brightness.dark;
  final ink = isDark ? const Color(0xFFF6F6F8) : const Color(0xFF111214);
  final sz = emptyIconSize ?? (MediaQuery.sizeOf(context).width < 320 ? 36.0 : 48.0);
  return ColoredBox(
    color: isDark ? const Color(0xFF121216) : const Color(0xFFE6E4DD),
    child: Center(
      child: Icon(
        Icons.queue_music_rounded,
        size: sz,
        color: ink.withValues(alpha: isDark ? 0.36 : 0.44),
      ),
    ),
  );
}

class PlaylistPage extends StatefulWidget {
  const PlaylistPage({super.key, required this.id});
  final String id;
  @override
  State<PlaylistPage> createState() => _PlaylistPageState();
}

class _PlaylistPageState extends State<PlaylistPage> {
  bool _searching = false;
  String _query = '';
  final _searchCtrl = TextEditingController();
  final _searchFocus = FocusNode();
  List<PlaylistInfo> _playlists = playlistsSync ?? const [];
  bool _loaded = playlistsSync != null;
  Timer? _debounce;
  bool _loading = false;
  bool _pendingReload = false;

  void _onPlaylistsChanged() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 90), _loadPlaylists);
  }

  Future<void> _loadPlaylists() async {
    if (_loading) {
      _pendingReload = true;
      return;
    }
    _loading = true;
    _pendingReload = false;
    try {
      final list = await playlists();
      playlistsSync = list;
      if (mounted) {
        setState(() {
          _playlists = list;
          _loaded = true;
        });
      }
    } catch (_) {
      if (mounted && !_loaded) setState(() => _loaded = true);
    } finally {
      _loading = false;
      if (_pendingReload && mounted) {
        _pendingReload = false;
        unawaited(_loadPlaylists());
      }
    }
  }

  @override
  void initState() {
    super.initState();
    playlistsVersion.addListener(_onPlaylistsChanged);
    _loadPlaylists();
    if (TileOrder.instance.order.isEmpty) {
      TileOrder.instance.load().then((_) {
        if (mounted) setState(() {});
      }).catchError((_) {});
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    playlistsVersion.removeListener(_onPlaylistsChanged);
    _searchCtrl.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  List<Track> _visibleTracks() {
    final p = (playlistsSync ?? const <PlaylistInfo>[]).where((x) => x.id == widget.id).firstOrNull;
    final all = p?.tracks ?? const <Track>[];
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return all;
    return [for (final t in all) if (_trackMatchesQueryLower(t, q)) t];
  }

  void _toggleSearch() {
    tick();
    setState(() {
      _searching = !_searching;
      if (!_searching) {
        _query = '';
        _searchCtrl.clear();
      }
    });
    if (_searching) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _searchFocus.requestFocus();
      });
    } else {
      _searchFocus.unfocus();
    }
  }

  void _closeSearch() {
    if (!_searching && _query.isEmpty) return;
    setState(() {
      _searching = false;
      _query = '';
      _searchCtrl.clear();
    });
    _searchFocus.unfocus();
  }

  Future<void> _openPlaylistMenu(PlaylistInfo p) async {
    tick();
    final messenger = ScaffoldMessenger.maybeOf(context);
    final order = TileOrder.instance;
    final allIds = [for (final item in _playlists) item.id];
    final isFlowOuter = isFlowSurfacePreset();
    final isDarkOuter = Theme.of(context).brightness == Brightness.dark;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: isFlowOuter
          ? (isDarkOuter ? const Color(0xFF000000) : const Color(0xFFF4F3EE))
          : null,
      showDragHandle: true,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 520),
      builder: (ctx) {
        final isFlow = isFlowSurfacePreset();
        final isDark = Theme.of(ctx).brightness == Brightness.dark;
        final cs = Theme.of(ctx).colorScheme;
        final ink = isFlow ? (isDark ? const Color(0xFFFFFFFF) : const Color(0xFF101012)) : cs.onSurface;
        final subColor = isFlow ? ink.withValues(alpha: 0.54) : cs.onSurfaceVariant;
        final pinned = order.isPinned(p.id);
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                  child: Row(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: SizedBox.square(
                          dimension: 48,
                          child: playlistCoverWidget(ctx, p, emptyIconSize: 22),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              p.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: ink),
                            ),
                            Text(
                              tracksWord(p.tracks.length),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12.5, color: subColor),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                ListenableBuilder(
                    listenable: Listenable.merge([
                      OfflineManager.instance.autoOfflinePlaylists,
                      OfflineManager.instance.autoOfflinePlaylistIds,
                    ]),
                    builder: (_, _) {
                      final enabled = OfflineManager.instance.isPlaylistAutoDownloadEnabled(p.id);
                      void toggle(bool v) {
                        tick();
                        unawaited(
                          OfflineManager.instance.setPlaylistAutoDownload(
                            p.id,
                            v,
                            allPlaylistIds: allIds,
                          ),
                        );
                      }
                      return ListTile(
                        key: const ValueKey('playlist_menu_auto_download_tile'),
                        tileColor: Colors.transparent,
                        leading: Icon(
                          enabled ? Icons.download_done_rounded : Icons.download_for_offline_outlined,
                          color: enabled ? (isFlow ? ink : cs.primary) : ink,
                        ),
                        title: Text(
                          tr('Download automático desta playlist'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: ink, fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(
                          tr('Baixar faixas ao adicionar a esta playlist'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, color: subColor),
                        ),
                        trailing: PolySettingsSwitch(
                          key: const ValueKey('playlist_menu_auto_download_switch'),
                          value: enabled,
                          onChanged: toggle,
                        ),
                        onTap: () => toggle(!enabled),
                      );
                    },
                  ),
                ListTile(
                  key: const ValueKey('playlist_menu_cover_tile'),
                  tileColor: Colors.transparent,
                  leading: Icon(Icons.photo_camera_outlined, color: ink),
                  title: Text(tr('Alterar capa'), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: ink)),
                  onTap: () {
                    Navigator.pop(ctx);
                    showCustomizePlaylistCoverSheet(context, p);
                  },
                ),
                ListTile(
                  key: const ValueKey('playlist_menu_pin_tile'),
                  tileColor: Colors.transparent,
                  leading: Icon(
                    pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
                    color: pinned ? (isFlow ? ink : cs.primary) : ink,
                  ),
                  title: Text(
                    pinned ? tr('Desafixar') : tr('Fixar'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: ink),
                  ),
                  onTap: () async {
                    Navigator.pop(ctx);
                    await order.togglePin(p.id);
                    playlistsVersion.value++;
                    messenger?.showSnackBar(
                      SnackBar(
                        content: Text(
                          order.isPinned(p.id)
                              ? tr('Bloco fixado no lugar')
                              : tr('Bloco desafixado'),
                        ),
                      ),
                    );
                  },
                ),
                ListTile(
                  key: const ValueKey('playlist_menu_share_tile'),
                  tileColor: Colors.transparent,
                  leading: Icon(Icons.share_rounded, color: ink),
                  title: Text(tr('Compartilhar'), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: ink)),
                  onTap: () {
                    Navigator.pop(ctx);
                    sharePlaylist(context, p);
                  },
                ),
                ListTile(
                  key: const ValueKey('playlist_menu_delete_tile'),
                  tileColor: Colors.transparent,
                  leading: Icon(Icons.delete_outline_rounded, color: cs.error),
                  title: Text(
                    tr('Excluir playlist'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: cs.error),
                  ),
                  onTap: () async {
                    Navigator.pop(ctx);
                    if (!mounted) return;
                    if (!await showPolyConfirmDialog(
                      context,
                      title: tr('Excluir «{n}»?').replaceAll('{n}', p.name),
                      message: tr('A playlist será excluída permanentemente.'),
                    )) {
                      return;
                    }
                    await deletePlaylist(id: widget.id);
                    unawaited(OfflineManager.instance.removePlaylistAutoDownloadId(widget.id));
                    await TileOrder.instance.removeTile(widget.id);
                    playlistsVersion.value++;
                    if (mounted) Navigator.pop(context);
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) => WithSelection(builder: _page, allTracks: _visibleTracks, floating: false);

  Widget _page(BuildContext context, TrackSelection sel) {
    final t = Theme.of(context);
    final isFlow = isFlowSurfacePreset();
    final isDark = t.brightness == Brightness.dark;
    final flowBg = isDark ? const Color(0xFF000000) : const Color(0xFFF4F3EE);
    final flowInk = isDark ? const Color(0xFFFFFFFF) : const Color(0xFF101012);
    final flowPriFg = isDark ? const Color(0xFF050506) : const Color(0xFFFFFFFF);
    final flowHairlineStrong = flowInk.withValues(alpha: isDark ? 0.20 : 0.18);
    final p = _playlists.where((x) => x.id == widget.id).firstOrNull;
    final mq = MediaQuery.of(context);
    final w = mq.size.width;
    final h = mq.size.height;
    final coverD = h < 500 ? 112.0 : (h < 640 || w < 340 ? 152.0 : 200.0);
    final hPad = w < 340 ? 12.0 : 16.0;
    final compactBtns = w < 380;
    final appBarBtnStyle = w < 360 ? IconButton.styleFrom(visualDensity: VisualDensity.compact, tapTargetSize: MaterialTapTargetSize.shrinkWrap) : null;
    final q = _query.trim().toLowerCase();
    final hasFilter = _searching && q.isNotEmpty;
    final fullTracks = p?.tracks ?? const <Track>[];
    final pairs = <(int, Track)>[
      for (var i = 0; i < fullTracks.length; i++)
        if (q.isEmpty || _trackMatchesQueryLower(fullTracks[i], q)) (i, fullTracks[i]),
    ];
    final filteredTracks = [for (final pair in pairs) pair.$2];

    final customCover = p == null ? null : TileOrder.instance.playlistCover(p.id);
    String? fallbackArtwork;
    for (final track in fullTracks) {
      final a = track.artwork?.trim();
      if (a != null && a.isNotEmpty) {
        fallbackArtwork = a;
        break;
      }
    }
    final coverUrl = (customCover != null && customCover.isNotEmpty) ? customCover : fallbackArtwork;

    final scrollBody = CustomScrollView(scrollCacheExtent: const ScrollCacheExtent.pixels(450.0), slivers: [
      if (!hasFilter)
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: hPad),
          sliver: SliverList.list(children: [
            Center(
              child: GestureDetector(
                onTap: p == null ? null : () => showCustomizePlaylistCoverSheet(context, p),
                child: Container(
                  decoration: isFlow
                      ? BoxDecoration(
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: flowInk.withValues(alpha: 0.16),
                            width: 1,
                          ),
                        )
                      : null,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(isFlow ? 13 : (coverD < 140 ? 24 : 32)),
                    child: SizedBox.square(
                      dimension: coverD,
                      child: Stack(fit: StackFit.expand, children: [
                        if (p == null || coverUrl == null)
                          ColoredBox(
                            color: isFlow
                                ? (isDark ? const Color(0xFF0E0E12) : const Color(0xFFE6E4DD))
                                : t.colorScheme.primaryContainer,
                            child: Icon(
                              Icons.queue_music_rounded,
                              size: coverD * 0.36,
                              color: isFlow ? flowInk.withValues(alpha: 0.42) : null,
                            ),
                          )
                        else
                          artImage(coverUrl),
                        if (p != null)
                          Positioned(
                            right: 10,
                            bottom: 10,
                            child: CircleAvatar(
                              radius: 17,
                              backgroundColor: Colors.black.withValues(alpha: 0.55),
                              child: const Icon(Icons.photo_camera_outlined, size: 17, color: Colors.white),
                            ),
                          ),
                      ]),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            if (p != null) ...[
              Text(
                p.name,
                textAlign: TextAlign.center,
                style: isFlow
                    ? TextStyle(
                        fontSize: 25,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.7,
                        color: flowInk,
                      )
                    : t.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800),
              ),
              Text(
                tracksWord(fullTracks.length),
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: isFlow ? flowInk.withValues(alpha: 0.54) : t.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 16),
              if (fullTracks.isNotEmpty)
                Row(children: [
                  Expanded(
                    child: FilledButton.icon(
                      style: isFlow
                          ? FilledButton.styleFrom(
                              backgroundColor: flowInk,
                              foregroundColor: flowPriFg,
                              elevation: 0,
                              shape: const StadiumBorder(),
                              minimumSize: Size.fromHeight(compactBtns ? 44 : 48),
                              padding: EdgeInsets.symmetric(horizontal: compactBtns ? 10 : 18),
                            )
                          : FilledButton.styleFrom(
                              minimumSize: Size.fromHeight(compactBtns ? 46 : 52),
                              padding: EdgeInsets.symmetric(horizontal: compactBtns ? 10 : 18),
                            ),
                      onPressed: () => audio.playList(fullTracks, 0, shuffle: false),
                      icon: const Icon(Icons.play_arrow_rounded),
                      label: Text(tr('Ouvir'), maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton.tonalIcon(
                      style: isFlow
                          ? FilledButton.styleFrom(
                              backgroundColor: Colors.transparent,
                              foregroundColor: flowInk,
                              elevation: 0,
                              shape: StadiumBorder(
                                side: BorderSide(color: flowHairlineStrong, width: 1),
                              ),
                              minimumSize: Size.fromHeight(compactBtns ? 44 : 48),
                              padding: EdgeInsets.symmetric(horizontal: compactBtns ? 10 : 18),
                            )
                          : FilledButton.styleFrom(
                              minimumSize: Size.fromHeight(compactBtns ? 46 : 52),
                              padding: EdgeInsets.symmetric(horizontal: compactBtns ? 10 : 18),
                            ),
                      onPressed: () => audio.playList(fullTracks, 0, shuffle: true),
                      icon: const Icon(Icons.shuffle_rounded),
                      label: Text(tr('Embaralhar'), maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                  ),
                  if (fullTracks.any((x) => x.source != 'local')) ...[
                    const SizedBox(width: 8),
                    _BatchOfflineButton(
                      targetId: p.id,
                      label: p.name,
                      tracks: fullTracks,
                      style: IconButton.styleFrom(
                        minimumSize: Size.square(compactBtns ? 44 : 48),
                        fixedSize: Size.square(compactBtns ? 44 : 48),
                        backgroundColor: isFlow ? Colors.transparent : null,
                        foregroundColor: isFlow ? flowInk : null,
                        side: isFlow ? BorderSide(color: flowHairlineStrong, width: 1) : null,
                      ),
                    ),
                  ],
                ]),
              const SizedBox(height: 16),
            ],
          ]),
        ),
      if (p != null)
        SliverPadding(
          padding: EdgeInsets.fromLTRB(hPad, hasFilter ? 4 : 0, hPad, 32),
          sliver: fullTracks.isEmpty
              ? SliverToBoxAdapter(child: _Empty(tr('Vazio. Adicione faixas em ⋮ → «Para playlist…»')))
              : (pairs.isEmpty
                  ? SliverToBoxAdapter(child: _Empty(tr('Nada encontrado')))
                  : TrackGroup(
                      sliver: true,
                      tracks: filteredTracks,
                      selection: sel,
                      onPlay: (fi) => audio.playList(fullTracks, pairs[fi].$1),
                      onRemove: (fi) async {
                        final target = fullTracks[pairs[fi].$1];
                        if (!await showPolyConfirmDialog(
                          context,
                          title: tr('Remover a faixa?'),
                          message: tr('Remover «{t}» da playlist?').replaceAll('{t}', target.title),
                        )) {
                          return;
                        }
                        await removeFromPlaylist(id: widget.id, source: target.source, trackId: target.id);
                        playlistsVersion.value++;
                      },
                      onReorder: q.isNotEmpty
                          ? null
                          : (newList) async {
                              await reorderPlaylistTracks(id: widget.id, tracks: newList);
                              playlistsVersion.value++;
                            },
                    )),
        ),
    ]);

    final pageBody = Column(
      children: [
        if (_searching)
          Padding(
            padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 8),
            child: _InlineM3SearchBar(
              controller: _searchCtrl,
              focusNode: _searchFocus,
              hint: tr('Buscar na playlist…'),
              compact: h < 460,
              onChanged: (v) => setState(() => _query = v),
              onClose: _closeSearch,
            ),
          ),
        Expanded(child: scrollBody),
      ],
    );

    return Scaffold(
      backgroundColor: isFlow ? flowBg : null,
      bottomNavigationBar: sel.active
          ? SelectionBar(
              selection: sel,
              onRemove: (ts) async {
                for (final x in ts) {
                  await removeFromPlaylist(id: widget.id, source: x.source, trackId: x.id);
                }
                playlistsVersion.value++;
              },
            )
          : const SafeArea(top: false, child: Column(mainAxisSize: MainAxisSize.min, children: [MiniPlayer()])),
      appBar: AppBar(
        backgroundColor: isFlow ? flowBg : null,
        surfaceTintColor: isFlow ? Colors.transparent : null,
        scrolledUnderElevation: isFlow ? 0 : null,
        actions: [
          if (p != null)
            IconButton(
              style: appBarBtnStyle,
              isSelected: _searching,
              tooltip: tr('Buscar na playlist'),
              icon: const Icon(Icons.search_rounded),
              onPressed: _toggleSearch,
            ),
          SelectAllButton(selection: sel),
          if (p != null)
            IconButton(
              key: const ValueKey('playlist_more_btn'),
              style: appBarBtnStyle,
              tooltip: tr('Mais'),
              icon: const Icon(Icons.more_vert_rounded),
              onPressed: () => _openPlaylistMenu(p),
            ),
        ],
      ),
      body: p == null
          ? Center(
              child: !_loaded
                  ? const PolyLiquidLoader()
                  : _Empty(tr('Playlist não encontrada')),
            )
          : (w >= 680
              ? Align(alignment: Alignment.topCenter, child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 680), child: pageBody))
              : pageBody),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty(this.text);
  final String text;
  @override
  Widget build(BuildContext context) =>
      Padding(padding: const EdgeInsets.all(24), child: Text(text, textAlign: TextAlign.center, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)));
}

class _NewPlaylistDialog extends StatefulWidget {
  const _NewPlaylistDialog();

  @override
  State<_NewPlaylistDialog> createState() => _NewPlaylistDialogState();
}

class _NewPlaylistDialogState extends State<_NewPlaylistDialog> {
  final _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isFlow = isFlowSurfacePreset();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark ? const Color(0xFF000000) : const Color(0xFFF4F3EE);
    final ink = isDark ? const Color(0xFFFFFFFF) : const Color(0xFF101012);
    final priFg = isDark ? const Color(0xFF050506) : const Color(0xFFFFFFFF);
    final border = ink.withValues(alpha: isDark ? 0.16 : 0.14);
    return AlertDialog(
      backgroundColor: isFlow ? bg : null,
      surfaceTintColor: isFlow ? Colors.transparent : null,
      shape: isFlow
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
              side: BorderSide(color: border, width: 1),
            )
          : null,
      scrollable: true,
      title: Text(
        tr('Nova playlist'),
        style: isFlow
            ? TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: ink)
            : null,
      ),
      content: TextField(
        controller: _ctrl,
        autofocus: true,
        style: isFlow ? TextStyle(color: ink) : null,
        decoration: isFlow
            ? InputDecoration(
                hintText: tr('Título'),
                hintStyle: TextStyle(color: ink.withValues(alpha: 0.42)),
                filled: true,
                fillColor: isDark ? Colors.white.withValues(alpha: 0.038) : Colors.white,
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: border, width: 1),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: ink.withValues(alpha: 0.36), width: 1.2),
                ),
              )
            : InputDecoration(hintText: tr('Título')),
        onSubmitted: (v) => Navigator.pop(context, v),
      ),
      actions: [
        TextButton(
          style: isFlow
              ? TextButton.styleFrom(foregroundColor: ink.withValues(alpha: 0.65))
              : null,
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Cancelar')),
        ),
        FilledButton(
          style: isFlow
              ? FilledButton.styleFrom(
                  backgroundColor: ink,
                  foregroundColor: priFg,
                  shape: const StadiumBorder(),
                  elevation: 0,
                )
              : null,
          onPressed: () => Navigator.pop(context, _ctrl.text),
          child: Text(tr('Criar')),
        ),
      ],
    );
  }
}

Future<PlaylistInfo?> newPlaylistDialog(BuildContext context) async {
  final name = await showDialog<String>(
    context: context,
    builder: (_) => const _NewPlaylistDialog(),
  );
  if (name == null || name.trim().isEmpty) return null;
  final p = await createPlaylist(name: name);
  playlistsVersion.value++;
  return p;
}

/// «Para playlist…»: pick one (or make a new one with the track in it).
Future<void> addToPlaylistSheet(BuildContext context, Track t) => addManyToPlaylistSheet(context, [t]);

class _AddToPlaylistChoice {
  const _AddToPlaylistChoice.createNew()
      : createNew = true,
        playlist = null;
  const _AddToPlaylistChoice.existing(PlaylistInfo this.playlist) : createNew = false;

  final bool createNew;
  final PlaylistInfo? playlist;
}

class _AddManyToPlaylistSheet extends StatefulWidget {
  const _AddManyToPlaylistSheet({required this.list});

  final List<PlaylistInfo> list;

  @override
  State<_AddManyToPlaylistSheet> createState() => _AddManyToPlaylistSheetState();
}

class _AddManyToPlaylistSheetState extends State<_AddManyToPlaylistSheet> {
  final _filterCtrl = TextEditingController();
  String _q = '';

  @override
  void dispose() {
    _filterCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isFlow = isFlowSurfacePreset();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isFlow ? (isDark ? const Color(0xFFFFFFFF) : const Color(0xFF101012)) : null;
    final subColor = isFlow ? ink!.withValues(alpha: 0.56) : null;
    final hairline = isFlow ? ink!.withValues(alpha: 0.14) : null;
    final qq = _q.trim().toLowerCase();
    final shown = [
      for (final p in widget.list)
        if (qq.isEmpty || p.name.toLowerCase().contains(qq)) p,
    ];
    Widget leadingIcon(IconData icon) {
      if (!isFlow) return SettingsIcon(icon);
      return Container(
        width: 38,
        height: 38,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: hairline!, width: 1),
        ),
        child: Icon(icon, size: 19, color: ink),
      );
    }

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.8),
          child: ListView(shrinkWrap: true, padding: EdgeInsets.zero, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                tr('Para playlist'),
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: ink),
              ),
            ),
            if (widget.list.length >= 6)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: PlaylistSearchPill(
                  controller: _filterCtrl,
                  hint: tr('Buscar playlists'),
                  autofocus: false,
                  onChanged: (v) => setState(() => _q = v),
                ),
              ),
            ListTile(
              tileColor: Colors.transparent,
              leading: leadingIcon(Icons.add_rounded),
              title: Text(tr('Nova playlist'), style: ink != null ? TextStyle(color: ink) : null),
              onTap: () => Navigator.pop(context, const _AddToPlaylistChoice.createNew()),
            ),
            for (final p in shown)
              ListTile(
                tileColor: Colors.transparent,
                leading: leadingIcon(Icons.queue_music_rounded),
                title: Text(
                  p.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ink != null ? TextStyle(color: ink) : null,
                ),
                subtitle: Text(
                  tracksWord(p.tracks.length),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: subColor != null ? TextStyle(color: subColor) : null,
                ),
                onTap: () => Navigator.pop(context, _AddToPlaylistChoice.existing(p)),
              ),
          ]),
        ),
      ),
    );
  }
}

/// «Para playlist…» for one or several tracks; true when they were added.
Future<bool> addManyToPlaylistSheet(BuildContext context, List<Track> ts) async {
  if (DesktopNavScope.peek(context) != null) {
    return showDesktopAddToPlaylistDialog(context, ts);
  }
  final List<PlaylistInfo> list;
  try {
    list = await playlists();
  } catch (_) {
    return false;
  }
  if (!context.mounted) return false;

  Future<bool> add(PlaylistInfo p) async {
    try {
      await addTracksToPlaylist(id: p.id, tracks: ts);
    } catch (_) {
      return false;
    }
    playlistsVersion.value++;
    unawaited(
      OfflineManager.instance.onTracksAddedToPlaylist(
        ts,
        playlistId: p.id,
        playlistName: p.name,
      ),
    );
    if (context.mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
        content: Text(ts.length == 1
            ? tr('Adicionado a «{n}»').replaceAll('{n}', p.name)
            : tr('{k} → «{n}»').replaceAll('{k}', tracksWord(ts.length)).replaceAll('{n}', p.name)),
      ));
    }
    return true;
  }

  final isFlow = isFlowSurfacePreset();
  final isDarkOuter = Theme.of(context).brightness == Brightness.dark;
  final choice = await showModalBottomSheet<_AddToPlaylistChoice>(
    context: context,
    backgroundColor: isFlow
        ? (isDarkOuter ? const Color(0xFF000000) : const Color(0xFFF4F3EE))
        : null,
    showDragHandle: true,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: 560),
    builder: (_) => _AddManyToPlaylistSheet(list: list),
  );
  if (choice == null) return false;
  if (choice.createNew) {
    if (!context.mounted) return false;
    final p = await newPlaylistDialog(context);
    if (p == null) return false;
    return add(p);
  }
  final chosen = choice.playlist;
  if (chosen == null) return false;
  return add(chosen);
}

/// Sleep timer sheet in Waveform Flow Surface (2px underline tabs + hairline rows) or M3 Expressive for legacy themes.
Future<void> sleepTimerSheet(BuildContext context) {
  if (DesktopNavScope.peek(context) != null) {
    return showDesktopSleepDialog(context);
  }
  final isFlow = isFlowSurfacePreset();
  final isDarkOuter = Theme.of(context).brightness == Brightness.dark;
  return showModalBottomSheet(
      context: context,
      backgroundColor: isFlow
          ? (isDarkOuter ? const Color(0xFF000000) : const Color(0xFFF4F3EE))
          : null,
      showDragHandle: true,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 560),
      builder: (ctx) {
        var mode = audio.sleepAfterTracks != null ? 1 : 0;
        return StatefulBuilder(
          builder: (ctx, setSheet) {
            final cs = Theme.of(ctx).colorScheme;
            final isDark = Theme.of(ctx).brightness == Brightness.dark;
            final flowInk = isDark ? const Color(0xFFFFFFFF) : const Color(0xFF101012);
            final flowInkSoft = flowInk.withValues(alpha: isDark ? 0.54 : 0.58);
            final flowHairline = flowInk.withValues(alpha: isDark ? 0.12 : 0.12);
            final at = audio.sleepAt;
            final left = at?.difference(DateTime.now());
            final active = at != null || audio.sleepAfterTracks != null;
            String? activeSub;
            if (audio.sleepAfterTracks != null) {
              activeSub = tr('Pausa em {n} faixa(s)').replaceAll('{n}', '${audio.sleepAfterTracks}');
            } else if (left != null) {
              activeSub = tr('Pausa em {n} min').replaceAll('{n}', '${(left.inMinutes + 1).clamp(1, 999)}');
            }

            final timeRows = <(int, String)>[
              (15, tr('15 minutos')),
              (30, tr('30 minutos')),
              (45, tr('45 minutos')),
              (60, tr('1 hora')),
              (90, tr('1,5 hora')),
            ];
            final trackRows = <(int, String)>[
              (1, tr('Após a faixa atual')),
              (3, tr('Após 3 faixas')),
              (5, tr('Após 5 faixas')),
            ];

            Widget modeSwitcher;
            if (isFlow) {
              final tabLabels = [tr('Por tempo'), tr('Por faixas')];
              modeSwitcher = Container(
                decoration: BoxDecoration(
                  border: Border(bottom: BorderSide(color: flowHairline, width: 1)),
                ),
                child: Row(
                  children: [
                    for (var i = 0; i < tabLabels.length; i++) ...[
                      if (i > 0) const SizedBox(width: 22),
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () {
                          tick();
                          setSheet(() => mode = i);
                        },
                        child: IntrinsicWidth(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Padding(
                                padding: const EdgeInsets.only(top: 2, bottom: 9),
                                child: Text(
                                  tabLabels[i],
                                  style: TextStyle(
                                    fontSize: 13.4,
                                    fontWeight: mode == i ? FontWeight.w700 : FontWeight.w500,
                                    color: mode == i ? flowInk : flowInkSoft,
                                  ),
                                ),
                              ),
                              AnimatedContainer(
                                duration: const Duration(milliseconds: 180),
                                height: 2,
                                decoration: BoxDecoration(
                                  color: mode == i ? flowInk : Colors.transparent,
                                  borderRadius: BorderRadius.circular(2),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              );
            } else {
              modeSwitcher = PillSwitch(
                items: [
                  (Icons.schedule_rounded, tr('Por tempo')),
                  (Icons.music_note_rounded, tr('Por faixas')),
                ],
                selected: mode,
                onChanged: (i) {
                  tick();
                  setSheet(() => mode = i);
                },
              );
            }

            return SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.88),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          if (isFlow)
                            Container(
                              width: 36,
                              height: 36,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: flowHairline, width: 1),
                              ),
                              alignment: Alignment.center,
                              child: Icon(Icons.bedtime_outlined, size: 18, color: flowInk),
                            )
                          else
                            const SettingsIcon(Icons.bedtime_rounded),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  tr('Timer de sono'),
                                  style: TextStyle(
                                    fontSize: 20,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: isFlow ? -0.4 : null,
                                    color: isFlow ? flowInk : null,
                                  ),
                                ),
                                if (activeSub != null)
                                  Text(
                                    activeSub,
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: isFlow ? flowInkSoft : cs.primary,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          if (active)
                            FilledButton.tonal(
                              style: isFlow
                                  ? FilledButton.styleFrom(
                                      backgroundColor: Colors.transparent,
                                      foregroundColor: flowInk,
                                      elevation: 0,
                                      visualDensity: VisualDensity.compact,
                                      shape: StadiumBorder(
                                        side: BorderSide(color: flowHairline, width: 1),
                                      ),
                                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                                    )
                                  : FilledButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                      shape: const StadiumBorder(),
                                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                                    ),
                              onPressed: () {
                                tick();
                                audio.setSleepTimer(null);
                                audio.setSleepAfterTracks(null);
                                Navigator.pop(ctx);
                              },
                              child: Text(tr('Redefinir')),
                            ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      modeSwitcher,
                      const SizedBox(height: 12),
                      Container(
                        decoration: BoxDecoration(
                          color: isFlow ? Colors.transparent : cs.surfaceContainer,
                          borderRadius: BorderRadius.circular(isFlow ? 14 : 24),
                          border: isFlow ? Border.all(color: flowHairline, width: 1) : null,
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: mode == 0
                              ? [
                                  for (var i = 0; i < timeRows.length; i++) ...[
                                    if (i > 0)
                                      Divider(
                                        height: 1,
                                        thickness: isFlow ? 1 : 0.5,
                                        indent: isFlow ? 0 : 20,
                                        endIndent: isFlow ? 0 : 20,
                                        color: isFlow
                                            ? flowHairline
                                            : cs.outlineVariant.withValues(alpha: .35),
                                      ),
                                    ListTile(
                                      tileColor: Colors.transparent,
                                      title: Text(
                                        timeRows[i].$2,
                                        style: TextStyle(
                                          fontWeight: FontWeight.w600,
                                          color: isFlow ? flowInk : null,
                                        ),
                                      ),
                                      trailing: Icon(
                                        Icons.chevron_right_rounded,
                                        color: isFlow ? flowInkSoft : cs.onSurfaceVariant,
                                      ),
                                      onTap: () {
                                        tick();
                                        audio.setSleepAfterTracks(null);
                                        audio.setSleepTimer(Duration(minutes: timeRows[i].$1));
                                        Navigator.pop(ctx);
                                      },
                                    ),
                                  ],
                                ]
                              : [
                                  for (var i = 0; i < trackRows.length; i++) ...[
                                    if (i > 0)
                                      Divider(
                                        height: 1,
                                        thickness: isFlow ? 1 : 0.5,
                                        indent: isFlow ? 0 : 20,
                                        endIndent: isFlow ? 0 : 20,
                                        color: isFlow
                                            ? flowHairline
                                            : cs.outlineVariant.withValues(alpha: .35),
                                      ),
                                    ListTile(
                                      tileColor: Colors.transparent,
                                      title: Text(
                                        trackRows[i].$2,
                                        style: TextStyle(
                                          fontWeight: FontWeight.w600,
                                          color: isFlow ? flowInk : null,
                                        ),
                                      ),
                                      trailing: Icon(
                                        Icons.chevron_right_rounded,
                                        color: isFlow ? flowInkSoft : cs.onSurfaceVariant,
                                      ),
                                      onTap: () {
                                        tick();
                                        audio.setSleepTimer(null);
                                        audio.setSleepAfterTracks(trackRows[i].$1);
                                        Navigator.pop(ctx);
                                      },
                                    ),
                                  ],
                                ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
}

/// Tracks imported from the phone + the import button.
/// In liked, a playlist or added from the phone — what [deleteFromLibrary] can remove.
Future<bool> inLibrary(Track t) async {
  if (t.source == 'local') return true;
  final key = '${t.source}:${t.id}';
  final favs = await favorites().catchError((_) => <Track>[]);
  if (favs.any((f) => '${f.source}:${f.id}' == key)) return true;
  final pls = await playlists().catchError((_) => <PlaylistInfo>[]);
  return pls.any((p) => p.tracks.any((x) => '${x.source}:${x.id}' == key));
}

/// Out of the whole library: liked, every playlist that has it, and the file itself
/// for a track added from the phone.
Future<void> deleteFromLibrary(BuildContext context, Track t) async {
  final favs = await favorites().catchError((_) => <Track>[]);
  final pls = await playlists().catchError((_) => <PlaylistInfo>[]);
  final key = '${t.source}:${t.id}';
  final liked = favs.any((f) => '${f.source}:${f.id}' == key);
  final inPls = [for (final p in pls) if (p.tracks.any((x) => '${x.source}:${x.id}' == key)) p];
  if (!context.mounted) return;
  final where = [
    if (liked) tr('das curtidas'),
    if (inPls.isNotEmpty) tr('das playlists: {n}').replaceAll('{n}', '${inPls.length}'),
    if (t.source == 'local') tr('do dispositivo'),
  ].join(', ');
  if (!await showPolyConfirmDialog(
    context,
    title: tr('Remover a faixa?'),
    message: tr('«{t}» será removida {w}.').replaceAll('{t}', t.title).replaceAll('{w}', where),
  )) {
    return;
  }
  try {
    if (liked) await toggleTrackFavoriteWithWave(t);
    for (final p in inPls) {
      await removeFromPlaylist(id: p.id, source: t.source, trackId: t.id);
    }
    if (t.source == 'local') await deleteImported(id: t.id);
  } catch (_) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('Não foi possível excluir a faixa'))));
  }
  if (liked) favoritesVersion.value++;
  if (inPls.isNotEmpty) playlistsVersion.value++;
  if (!liked && inPls.isEmpty) playlistsVersion.value++;
}


/// Clears static in-memory library/favorites caches on sign-out or account switch.
void resetLibraryMemoryCaches() {
  playlistsSync = null;
  _FavoritesPageState._cachedFavs = const [];
}

/// Tap on the stats: the most-listened artists.
Future<void> topArtistsSheet(BuildContext context, {List<(String, int)>? of}) async {
  final top = of ?? await topArtists(limit: 10);
  if (!context.mounted) return;
  final isFlow = isFlowSurfacePreset();
  final isDarkOuter = Theme.of(context).brightness == Brightness.dark;
  await showModalBottomSheet(
    context: context,
    backgroundColor: isFlow
        ? (isDarkOuter ? const Color(0xFF000000) : const Color(0xFFF4F3EE))
        : null,
    showDragHandle: true,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: 560),
    builder: (ctx) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.8),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          children: [
            Text(tr('Top artistas'), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            if (top.isEmpty) _Empty(tr('Ouça alguma coisa — as estatísticas aparecerão aqui')),
            for (var i = 0; i < top.length; i++)
              ListTile(
                tileColor: Colors.transparent,
                leading: Text('${i + 1}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                title: Text(top[i].$1, maxLines: 1, overflow: TextOverflow.ellipsis),
                trailing: Text('${top[i].$2}'),
              ),
          ],
        ),
      ),
    ),
  );
}

