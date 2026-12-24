import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'poly_liquid_loader.dart' show PolyLiquidLoader;

import 'art.dart';
import 'artist_page.dart' show downloadsVersion, removeTrackDownload;
import 'confirm_dialog.dart';
import 'desktop/desktop_theme_tokens.dart'
    show DesktopNavController, DesktopNavTab;
import 'desktop/desktop_window_chrome.dart';
import 'flow_surface.dart'
    show FlowTrackRowHighlight;
import 'i18n.dart';
import 'library_page.dart' show playlistsVersion;
import 'main.dart' show audio;
import 'music_folder.dart';
import 'offline_manager.dart';
import 'poly_settings_controls.dart' show PolySettingsSwitch;
import 'settings_page.dart' show tick;
import 'src/rust/api/core.dart';
import 'src/rust/api/library.dart' show PlaylistInfo, playlists, setSetting;
import 'theme.dart' show isFlowSurfacePreset;
import 'tile_order.dart' show TileOrder;

/// Virtual playlist ID used by `DesktopNavController.openPlaylist` so Desktop
/// opens «Baixados» inline inside the center pane (keeping sidebar + player bar).
const String downloadsTileId = '__downloads__';

bool _isMobilePlatformForWifiGate() =>
    false;

/// Builds the dynamic subtitle for "Download automático de playlists" across Settings & Downloads.
String formatAutoDownloadPlaylistsSubtitle(List<PlaylistInfo> allPlaylists) {
  final mgr = OfflineManager.instance;
  if (mgr.autoOfflinePlaylists.value) {
    return tr('Todas as playlists · ao adicionar');
  }
  final ids = mgr.autoOfflinePlaylistIds.value;
  if (ids.isEmpty) {
    return tr('Baixar faixas ao adicionar à playlist');
  }
  final matchedNames = <String>[
    for (final p in allPlaylists)
      if (ids.contains(p.id)) p.name,
  ];
  if (matchedNames.isNotEmpty && matchedNames.length <= 2) {
    return tr('Selecionadas: {n}').replaceAll('{n}', matchedNames.join(', '));
  }
  final count = matchedNames.isNotEmpty ? matchedNames.length : ids.length;
  return tr('Playlists selecionadas: {c}').replaceAll('{c}', '$count');
}

/// Builds the compact status badge text for the "Escolher playlists" row (empty when none active).
String formatAutoDownloadPlaylistsBadge(List<PlaylistInfo> allPlaylists) {
  final mgr = OfflineManager.instance;
  if (mgr.autoOfflinePlaylists.value) {
    return tr('Todas as playlists');
  }
  final ids = mgr.autoOfflinePlaylistIds.value;
  if (ids.isEmpty) return '';
  final matchedCount = allPlaylists.isEmpty
      ? ids.length
      : allPlaylists.where((p) => ids.contains(p.id)).length;
  final count = matchedCount > 0 ? matchedCount : ids.length;
  return '$count';
}

/// Opens the responsive Playlist Auto-Download Picker:
/// - Crisp modal dialog on Desktop / wide layouts
/// - Sleek bottom sheet on Mobile
Future<void> showAutoDownloadPlaylistsPicker(BuildContext context) async {
  await showDialog<void>(
      context: context,
      builder: (ctx) => const _AutoDownloadPlaylistsDialog(),
    );
    return;

}

class _AutoDownloadPlaylistsDialog extends StatelessWidget {
  const _AutoDownloadPlaylistsDialog();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final isFlow = isFlowSurfacePreset();
    final ink = isDark ? const Color(0xFFFFFFFF) : const Color(0xFF101012);
    final bg = isFlow
        ? (isDark ? const Color(0xFF000000) : const Color(0xFFF4F3EE))
        : cs.surfaceContainerHigh;
    final border = isFlow
        ? ink.withValues(alpha: isDark ? 0.18 : 0.16)
        : cs.outlineVariant.withValues(alpha: 0.55);

    return Dialog(
      backgroundColor: bg,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: border, width: 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460, maxHeight: 580),
        child: const _AutoDownloadPlaylistsPickerBody(isDialog: true),
      ),
    );
  }
}

class _AutoDownloadPlaylistsPickerBody extends StatefulWidget {
  const _AutoDownloadPlaylistsPickerBody({required this.isDialog});

  final bool isDialog;

  @override
  State<_AutoDownloadPlaylistsPickerBody> createState() =>
      _AutoDownloadPlaylistsPickerBodyState();
}

class _AutoDownloadPlaylistsPickerBodyState
    extends State<_AutoDownloadPlaylistsPickerBody> {
  final TextEditingController _searchCtrl = TextEditingController();
  List<PlaylistInfo> _playlists = const [];
  bool _loading = true;
  String _query = '';

  @override
  void initState() {
    super.initState();
    playlistsVersion.addListener(_reload);
    _reload();
  }

  @override
  void dispose() {
    playlistsVersion.removeListener(_reload);
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    try {
      final list = await playlists();
      if (!mounted) return;
      setState(() {
        _playlists = list;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Widget _playlistThumb(
    PlaylistInfo p,
    ColorScheme cs,
    bool isFlow,
    bool isDark,
    Color ink,
  ) {
    final customCover = TileOrder.instance.playlistCover(p.id);
    String? art = (customCover != null && customCover.isNotEmpty) ? customCover : null;
    if (art == null) {
      for (final t in p.tracks) {
        if (t.artwork != null && t.artwork!.isNotEmpty) {
          art = t.artwork;
          break;
        }
      }
    }
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isFlow
              ? ink.withValues(alpha: isDark ? 0.14 : 0.14)
              : cs.outlineVariant.withValues(alpha: 0.45),
          width: 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: art != null
          ? artImage(art, size: 40)
          : ColoredBox(
              color: isFlow
                  ? (isDark ? const Color(0xFF0E0E12) : const Color(0xFFE6E4DD))
                  : cs.surfaceContainerHighest,
              child: Icon(
                Icons.queue_music_rounded,
                size: 19,
                color: isFlow ? ink.withValues(alpha: 0.50) : cs.onSurfaceVariant,
              ),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final isFlow = isFlowSurfacePreset();
    final ink = isDark ? const Color(0xFFFFFFFF) : const Color(0xFF101012);
    final inkSoft = ink.withValues(alpha: isDark ? 0.56 : 0.60);
    final cardBg = isFlow
        ? (isDark ? const Color(0xFF000000) : const Color(0xFFF4F3EE))
        : cs.surfaceContainerHighest.withValues(alpha: isDark ? 0.34 : 0.50);
    final borderColor = isFlow
        ? ink.withValues(alpha: isDark ? 0.18 : 0.18)
        : cs.outlineVariant.withValues(alpha: 0.55);
    final dividerColor = isFlow
        ? ink.withValues(alpha: isDark ? 0.10 : 0.11)
        : cs.outlineVariant.withValues(alpha: 0.35);
    final titleColor = isFlow ? ink : cs.onSurface;
    final subtitleColor = isFlow ? inkSoft : cs.onSurfaceVariant;
    final priFg = isDark ? const Color(0xFF050506) : const Color(0xFFFFFFFF);

    final mgr = OfflineManager.instance;
    final allIds = [for (final p in _playlists) p.id];
    final qLower = _query.trim().toLowerCase();
    final shown = qLower.isEmpty
        ? _playlists
        : [
            for (final p in _playlists)
              if (p.name.toLowerCase().contains(qLower)) p,
          ];

    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: widget.isDialog
                ? 580
                : MediaQuery.of(context).size.height * 0.82,
          ),
          child: ListenableBuilder(
            listenable: Listenable.merge([
              mgr.autoOfflinePlaylists,
              mgr.autoOfflinePlaylistIds,
            ]),
            builder: (context, _) {
              final allOn = mgr.autoOfflinePlaylists.value;
              return Padding(
                padding: EdgeInsets.fromLTRB(
                  18,
                  widget.isDialog ? 18 : 4,
                  18,
                  widget.isDialog ? 16 : 18,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                tr('Download automático de playlists'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: -0.3,
                                  color: titleColor,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                tr('Escolha todas ou playlists específicas'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: subtitleColor,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (widget.isDialog)
                          IconButton(
                            tooltip: tr('Fechar'),
                            onPressed: () => Navigator.of(context).pop(),
                            icon: Icon(
                              Icons.close_rounded,
                              size: 20,
                              color: subtitleColor,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    // Top toggle card: «Todas as playlists»
                    Container(
                      decoration: BoxDecoration(
                        color: cardBg,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: allOn
                              ? (isFlow
                                  ? ink.withValues(alpha: isDark ? 0.30 : 0.28)
                                  : cs.primary.withValues(alpha: 0.55))
                              : borderColor,
                          width: 1,
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Material(
                        color: Colors.transparent,
                        child: InkWell(
                          onTap: () {
                            tick();
                            unawaited(mgr.setAutoOfflinePlaylists(!allOn));
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 13,
                              vertical: 11,
                            ),
                            child: Row(
                              children: [
                                Container(
                                  width: 30,
                                  height: 30,
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(9),
                                    border: Border.all(
                                      color: isFlow
                                          ? ink.withValues(alpha: allOn ? 0.28 : 0.14)
                                          : cs.outlineVariant.withValues(alpha: 0.55),
                                      width: 1,
                                    ),
                                  ),
                                  alignment: Alignment.center,
                                  child: Icon(
                                    Icons.playlist_add_check_rounded,
                                    size: 16,
                                    color: isFlow
                                        ? (allOn ? ink : inkSoft)
                                        : (allOn ? cs.primary : cs.onSurfaceVariant),
                                  ),
                                ),
                                const SizedBox(width: 11),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        tr('Todas as playlists'),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 13.4,
                                          fontWeight: FontWeight.w700,
                                          color: titleColor,
                                        ),
                                      ),
                                      const SizedBox(height: 1),
                                      Text(
                                        tr('Baixar faixas ao adicionar a qualquer playlist'),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11.2,
                                          color: subtitleColor,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                PolySettingsSwitch(
                                  key: const ValueKey('auto_dl_picker_all_switch'),
                                  value: allOn,
                                  onChanged: (v) {
                                    tick();
                                    unawaited(mgr.setAutoOfflinePlaylists(v));
                                  },
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (_playlists.length >= 6) ...[
                      const SizedBox(height: 10),
                      SizedBox(
                        height: 40,
                        child: TextField(
                          controller: _searchCtrl,
                          onChanged: (v) => setState(() => _query = v),
                          style: TextStyle(fontSize: 13.5, color: titleColor),
                          decoration: InputDecoration(
                            isDense: true,
                            hintText: tr('Buscar playlists'),
                            hintStyle: TextStyle(
                              fontSize: 13.5,
                              color: subtitleColor,
                            ),
                            filled: true,
                            fillColor: isFlow
                                ? ink.withValues(alpha: isDark ? 0.045 : 0.045)
                                : cs.surfaceContainerHighest.withValues(alpha: 0.55),
                            prefixIcon: Icon(
                              Icons.search_rounded,
                              size: 18,
                              color: subtitleColor,
                            ),
                            suffixIcon: _query.isEmpty
                                ? null
                                : IconButton(
                                    tooltip: tr('Limpar'),
                                    iconSize: 16,
                                    onPressed: () {
                                      _searchCtrl.clear();
                                      setState(() => _query = '');
                                    },
                                    icon: Icon(
                                      Icons.close_rounded,
                                      color: subtitleColor,
                                    ),
                                  ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: BorderSide(color: dividerColor, width: 1),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: BorderSide(color: borderColor, width: 1.2),
                            ),
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    Flexible(
                      child: _loading
                          ? const Padding(
                              padding: EdgeInsets.symmetric(vertical: 28),
                              child: Center(
                                child: SizedBox(
                                  width: 24,
                                  height: 24,
                                  child: PolyLiquidLoader(strokeWidth: 2),
                                ),
                              ),
                            )
                          : _playlists.isEmpty
                              ? Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                    vertical: 28,
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.queue_music_rounded,
                                        size: 32,
                                        color: subtitleColor,
                                      ),
                                      const SizedBox(height: 8),
                                      Text(
                                        tr('Ainda não há playlists'),
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          fontSize: 13.2,
                                          color: subtitleColor,
                                        ),
                                      ),
                                    ],
                                  ),
                                )
                              : shown.isEmpty
                                  ? Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 16,
                                        vertical: 24,
                                      ),
                                      child: Text(
                                        tr('Nada encontrado'),
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          fontSize: 13.2,
                                          color: subtitleColor,
                                        ),
                                      ),
                                    )
                                  : Container(
                                      decoration: BoxDecoration(
                                        color: cardBg,
                                        borderRadius: BorderRadius.circular(14),
                                        border: Border.all(
                                          color: borderColor,
                                          width: 1,
                                        ),
                                      ),
                                      clipBehavior: Clip.antiAlias,
                                      child: Material(
                                        color: Colors.transparent,
                                        child: ListView.separated(
                                          shrinkWrap: true,
                                          padding: EdgeInsets.zero,
                                          itemCount: shown.length,
                                          separatorBuilder: (_, _) => Divider(
                                            height: 1,
                                            thickness: 1,
                                            color: dividerColor,
                                          ),
                                          itemBuilder: (context, index) {
                                            final p = shown[index];
                                            final enabled =
                                                mgr.isPlaylistAutoDownloadEnabled(
                                              p.id,
                                            );
                                            final trackCountText =
                                                '${p.tracks.length} ${plural(p.tracks.length, 'faixa', 'faixas', 'track', 'tracks')}';
                                            void toggleItem(bool next) {
                                              tick();
                                              unawaited(
                                                mgr.setPlaylistAutoDownload(
                                                  p.id,
                                                  next,
                                                  allPlaylistIds: allIds,
                                                ),
                                              );
                                            }

                                            return InkWell(
                                              key: ValueKey('auto_dl_picker_row_${p.id}'),
                                              onTap: () => toggleItem(!enabled),
                                              child: Padding(
                                                padding: const EdgeInsets.symmetric(
                                                  horizontal: 12,
                                                  vertical: 9,
                                                ),
                                                child: Row(
                                                  children: [
                                                    _playlistThumb(
                                                      p,
                                                      cs,
                                                      isFlow,
                                                      isDark,
                                                      ink,
                                                    ),
                                                    const SizedBox(width: 11),
                                                    Expanded(
                                                      child: Column(
                                                        crossAxisAlignment:
                                                            CrossAxisAlignment.start,
                                                        mainAxisSize:
                                                            MainAxisSize.min,
                                                        children: [
                                                          Text(
                                                            p.name,
                                                            maxLines: 1,
                                                            overflow:
                                                                TextOverflow.ellipsis,
                                                            style: TextStyle(
                                                              fontSize: 13.2,
                                                              fontWeight:
                                                                  FontWeight.w600,
                                                              color: titleColor,
                                                            ),
                                                          ),
                                                          const SizedBox(height: 1),
                                                          Text(
                                                            trackCountText,
                                                            maxLines: 1,
                                                            overflow:
                                                                TextOverflow.ellipsis,
                                                            style: TextStyle(
                                                              fontSize: 11.2,
                                                              color: subtitleColor,
                                                            ),
                                                          ),
                                                        ],
                                                      ),
                                                    ),
                                                    const SizedBox(width: 8),
                                                    PolySettingsSwitch(
                                                      key: ValueKey(
                                                        'auto_dl_picker_item_${p.id}',
                                                      ),
                                                      value: enabled,
                                                      onChanged: toggleItem,
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            );
                                          },
                                        ),
                                      ),
                                    ),
                    ),
                    const SizedBox(height: 14),
                    SizedBox(
                      height: 42,
                      child: FilledButton(
                        style: isFlow
                            ? FilledButton.styleFrom(
                                backgroundColor: ink,
                                foregroundColor: priFg,
                                elevation: 0,
                                shape: const StadiumBorder(),
                              )
                            : FilledButton.styleFrom(
                                shape: const StadiumBorder(),
                              ),
                        onPressed: () {
                          tick();
                          Navigator.of(context).pop();
                        },
                        child: Text(
                          tr('Concluído'),
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Unified hairline auto-download control card for Downloads screens (Desktop & Mobile).
/// Exposes Favorites, Playlists (with per-playlist picker sub-row), and
/// (on Mobile when either is active) Wi-Fi-only switches.
class AutoDownloadControlPanel extends StatefulWidget {
  const AutoDownloadControlPanel({super.key});

  @override
  State<AutoDownloadControlPanel> createState() =>
      _AutoDownloadControlPanelState();
}

class _AutoDownloadControlPanelState extends State<AutoDownloadControlPanel> {
  List<PlaylistInfo> _playlists = const [];

  @override
  void initState() {
    super.initState();
    playlistsVersion.addListener(_reloadPlaylists);
    _reloadPlaylists();
  }

  @override
  void dispose() {
    playlistsVersion.removeListener(_reloadPlaylists);
    super.dispose();
  }

  Future<void> _reloadPlaylists() async {
    try {
      final list = await playlists();
      if (mounted) setState(() => _playlists = list);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final mgr = OfflineManager.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([
        mgr.autoOfflineFavs,
        mgr.autoOfflinePlaylists,
        mgr.autoOfflinePlaylistIds,
        mgr.autoOfflineWifiOnly,
      ]),
      builder: (context, _) {
        final favOn = mgr.autoOfflineFavs.value;
        final plAnyOn = mgr.hasAnyPlaylistAutoDownload;
        final wifiOnly = mgr.autoOfflineWifiOnly.value;
        final showWifiRow = _isMobilePlatformForWifiGate() && (favOn || plAnyOn);
        final plSubtitle = formatAutoDownloadPlaylistsSubtitle(_playlists);
        final plBadge = formatAutoDownloadPlaylistsBadge(_playlists);

        final theme = Theme.of(context);
        final cs = theme.colorScheme;
        final isDark = theme.brightness == Brightness.dark;
        final isFlow = isFlowSurfacePreset();
        final ink = isDark ? const Color(0xFFFFFFFF) : const Color(0xFF141416);
        final inkSoft = ink.withValues(alpha: isDark ? 0.56 : 0.60);
        final flowSurface =
            isDark ? const Color(0xFF0A0B0E) : const Color(0xFFECEAE3);
        final borderColor = isFlow
            ? ink.withValues(alpha: isDark ? 0.12 : 0.12)
            : cs.outlineVariant.withValues(alpha: 0.55);
        final dividerColor = isFlow
            ? ink.withValues(alpha: isDark ? 0.08 : 0.09)
            : cs.outlineVariant.withValues(alpha: 0.35);
        final titleColor = isFlow ? ink : cs.onSurface;
        final subtitleColor = isFlow ? inkSoft : cs.onSurfaceVariant;

        Widget buildRow({
          required Key switchKey,
          required IconData icon,
          required String title,
          required String subtitle,
          required bool value,
          required ValueChanged<bool> onChanged,
        }) {
          return InkWell(
            onTap: () {
              tick();
              onChanged(!value);
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
              child: Row(
                children: [
                  Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: isFlow
                            ? ink.withValues(alpha: value ? 0.24 : 0.14)
                            : cs.outlineVariant.withValues(alpha: 0.55),
                        width: 1,
                      ),
                    ),
                    alignment: Alignment.center,
                    child: Icon(
                      icon,
                      size: 15,
                      color: isFlow
                          ? (value ? ink : inkSoft)
                          : (value ? cs.primary : cs.onSurfaceVariant),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.6,
                            fontWeight: FontWeight.w700,
                            color: titleColor,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11, color: subtitleColor),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  PolySettingsSwitch(
                    key: switchKey,
                    value: value,
                    onChanged: (v) {
                      tick();
                      onChanged(v);
                    },
                  ),
                ],
              ),
            ),
          );
        }

        return Container(
          key: const ValueKey('auto_download_control_panel'),
          decoration: BoxDecoration(
            color: isFlow
                ? flowSurface
                : cs.surfaceContainerHighest.withValues(alpha: isDark ? 0.32 : 0.48),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: borderColor, width: 1),
          ),
          clipBehavior: Clip.antiAlias,
          child: Material(
            color: Colors.transparent,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                buildRow(
                  switchKey: const ValueKey('auto_download_panel_fav_switch'),
                  icon: favOn
                      ? Icons.favorite_rounded
                      : Icons.favorite_border_rounded,
                  title: tr('Download automático das curtidas'),
                  subtitle: tr('Baixar faixas ao adicionar às Curtidas'),
                  value: favOn,
                  onChanged: (v) => unawaited(mgr.setAutoOfflineFavs(v)),
                ),
                Divider(height: 1, thickness: 1, color: dividerColor),
                buildRow(
                  switchKey: const ValueKey('auto_download_panel_playlists_switch'),
                  icon: Icons.playlist_add_check_rounded,
                  title: tr('Download automático de playlists'),
                  subtitle: plSubtitle,
                  value: plAnyOn,
                  onChanged: (v) => unawaited(mgr.setAutoOfflinePlaylists(v)),
                ),
                Divider(height: 1, thickness: 1, color: dividerColor),
                InkWell(
                  key: const ValueKey('auto_download_panel_pick_playlists'),
                  onTap: () {
                    tick();
                    unawaited(showAutoDownloadPlaylistsPicker(context));
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9.5),
                    child: Row(
                      children: [
                        Container(
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: isFlow
                                  ? ink.withValues(alpha: plAnyOn ? 0.22 : 0.14)
                                  : cs.outlineVariant.withValues(alpha: 0.55),
                              width: 1,
                            ),
                          ),
                          alignment: Alignment.center,
                          child: Icon(
                            Icons.checklist_rounded,
                            size: 15,
                            color: isFlow
                                ? (plAnyOn ? ink : inkSoft)
                                : (plAnyOn ? cs.primary : cs.onSurfaceVariant),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            tr('Escolher playlists'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.4,
                              fontWeight: FontWeight.w600,
                              color: titleColor,
                            ),
                          ),
                        ),
                        if (plBadge.isNotEmpty) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2.5,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: isFlow
                                    ? ink.withValues(alpha: 0.22)
                                    : cs.outlineVariant.withValues(alpha: 0.65),
                                width: 1,
                              ),
                              color: isFlow
                                  ? ink.withValues(alpha: isDark ? 0.06 : 0.05)
                                  : cs.primaryContainer.withValues(alpha: 0.55),
                            ),
                            child: Text(
                              plBadge,
                              style: TextStyle(
                                fontSize: 10.6,
                                fontWeight: FontWeight.w700,
                                color: isFlow ? ink : cs.onPrimaryContainer,
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(width: 4),
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 18,
                          color: subtitleColor,
                        ),
                      ],
                    ),
                  ),
                ),
                AnimatedSize(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.topCenter,
                  child: !showWifiRow
                      ? const SizedBox.shrink()
                      : Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Divider(height: 1, thickness: 1, color: dividerColor),
                            buildRow(
                              switchKey:
                                  const ValueKey('auto_download_panel_wifi_switch'),
                              icon: Icons.wifi_rounded,
                              title: tr('Somente por Wi-Fi'),
                              subtitle: tr(
                                'Baixar automaticamente apenas com conexão Wi-Fi',
                              ),
                              value: wifiOnly,
                              onChanged: (v) =>
                                  unawaited(mgr.setAutoOfflineWifiOnly(v)),
                            ),
                          ],
                        ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

String _fmtTrackDur(double sec) {
  final s = sec.round();
  if (s <= 0) return '';
  final m = s ~/ 60;
  final rem = s % 60;
  return '$m:${rem.toString().padLeft(2, '0')}';
}

String _fmtBytesMb(int bytes) {
  final mb = bytes / (1024 * 1024);
  return '${decimal(mb, mb < 10 ? 1 : 0)} ${tr('MB')}';
}

Widget _trackCoverThumb(
  Track t,
  ColorScheme cs, {
  double size = 44,
  double radius = 10,
  bool isFlow = false,
  bool isDark = true,
}) {
  final flowSurface =
      isDark ? const Color(0xFF0A0B0E) : const Color(0xFFECEAE3);
  final flowInk = isDark ? const Color(0xFFFFFFFF) : const Color(0xFF141416);
  final thumb = ClipRRect(
    borderRadius: BorderRadius.circular(radius),
    child: SizedBox.square(
      dimension: size,
      child: (t.artwork != null && t.artwork!.isNotEmpty)
          ? artImage(t.artwork!, size: size)
          : ColoredBox(
              color: isFlow ? flowSurface : cs.surfaceContainerHighest,
              child: Icon(
                Icons.music_note_rounded,
                color: isFlow
                    ? flowInk.withValues(alpha: isDark ? 0.42 : 0.48)
                    : cs.onSurfaceVariant,
                size: size * 0.46,
              ),
            ),
    ),
  );
  if (!isFlow) return thumb;
  return Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(
        color: flowInk.withValues(alpha: isDark ? 0.10 : 0.11),
        width: 1,
      ),
    ),
    clipBehavior: Clip.antiAlias,
    child: thumb,
  );
}

String _downloadsEyebrow(String formatsSummary) {
  final fmt = formatsSummary.toUpperCase();
  return appLang.value == 'pt'
      ? 'BIBLIOTECA OFFLINE · FORMATO $fmt'
      : 'OFFLINE LIBRARY · $fmt';
}

String _clearCacheLabel() =>
    appLang.value == 'pt' ? 'Limpar cache' : 'Clear cache';

class _FlowFolderLink extends StatefulWidget {
  const _FlowFolderLink({
    required this.path,
    required this.onTap,
    required this.ink,
    required this.inkSoft,
  });

  final String path;
  final VoidCallback? onTap;
  final Color ink;
  final Color inkSoft;

  @override
  State<_FlowFolderLink> createState() => _FlowFolderLinkState();
}

class _FlowFolderLinkState extends State<_FlowFolderLink> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    final fg = _hovered && enabled ? widget.ink : widget.inkSoft;
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) {
        if (!_hovered) setState(() => _hovered = true);
      },
      onExit: (_) {
        if (_hovered) setState(() => _hovered = false);
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  widget.path,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.2,
                    fontWeight: FontWeight.w500,
                    color: fg,
                    decoration: _hovered && enabled
                        ? TextDecoration.underline
                        : TextDecoration.none,
                    decorationColor: fg.withValues(alpha: 0.72),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.north_east_rounded,
                size: 12.5,
                color: fg.withValues(alpha: 0.85),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FlowTextActionLink extends StatefulWidget {
  const _FlowTextActionLink({
    super.key,
    required this.label,
    required this.onTap,
    required this.ink,
    required this.inkSoft,
  });

  final String label;
  final VoidCallback onTap;
  final Color ink;
  final Color inkSoft;

  @override
  State<_FlowTextActionLink> createState() => _FlowTextActionLinkState();
}

class _FlowTextActionLinkState extends State<_FlowTextActionLink> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final fg = _hovered ? widget.ink : widget.inkSoft;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) {
        if (!_hovered) setState(() => _hovered = true);
      },
      onExit: (_) {
        if (_hovered) setState(() => _hovered = false);
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Text(
            widget.label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: fg,
              decoration:
                  _hovered ? TextDecoration.underline : TextDecoration.none,
              decorationColor: fg.withValues(alpha: 0.72),
            ),
          ),
        ),
      ),
    );
  }
}

class _FlowPrimaryPillButton extends StatefulWidget {
  const _FlowPrimaryPillButton({
    super.key,
    required this.label,
    required this.icon,
    required this.onTap,
    required this.isDark,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onTap;
  final bool isDark;

  @override
  State<_FlowPrimaryPillButton> createState() => _FlowPrimaryPillButtonState();
}

class _FlowPrimaryPillButtonState extends State<_FlowPrimaryPillButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final bg = widget.isDark
        ? (_hovered ? const Color(0xFFEBEBF0) : const Color(0xFFFFFFFF))
        : (_hovered ? const Color(0xFF232328) : const Color(0xFF141416));
    final fg =
        widget.isDark ? const Color(0xFF000000) : const Color(0xFFFFFFFF);
    return MouseRegion(
      cursor: widget.onTap != null
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
      onEnter: (_) {
        if (!_hovered) setState(() => _hovered = true);
      },
      onExit: (_) {
        if (_hovered) setState(() => _hovered = false);
      },
      child: Opacity(
        opacity: widget.onTap == null ? 0.38 : 1.0,
        child: Material(
          color: bg,
          borderRadius: BorderRadius.circular(999),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: widget.onTap,
            child: SizedBox(
              height: 36,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(widget.icon, size: 18, color: fg),
                    const SizedBox(width: 6),
                    Text(
                      widget.label,
                      style: TextStyle(
                        fontSize: 12.8,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.1,
                        color: fg,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _FlowGhostIconButton extends StatefulWidget {
  const _FlowGhostIconButton({
    super.key,
    required this.tooltip,
    required this.onTap,
    required this.isDark,
    this.icon,
    this.child,
    this.size = 36,
    this.iconSize = 17.5,
  });

  final String tooltip;
  final VoidCallback? onTap;
  final bool isDark;
  final IconData? icon;
  final Widget? child;
  final double size;
  final double iconSize;

  @override
  State<_FlowGhostIconButton> createState() => _FlowGhostIconButtonState();
}

class _FlowGhostIconButtonState extends State<_FlowGhostIconButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final ink =
        widget.isDark ? const Color(0xFFFFFFFF) : const Color(0xFF141416);
    final enabled = widget.onTap != null;
    final fill = _hovered && enabled
        ? ink.withValues(alpha: widget.isDark ? 0.10 : 0.08)
        : Colors.transparent;
    final border = ink.withValues(
      alpha: _hovered && enabled
          ? (widget.isDark ? 0.30 : 0.28)
          : (widget.isDark ? 0.18 : 0.16),
    );
    final fg = enabled ? ink : ink.withValues(alpha: 0.38);

    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: (_) {
          if (!_hovered) setState(() => _hovered = true);
        },
        onExit: (_) {
          if (_hovered) setState(() => _hovered = false);
        },
        child: Material(
          color: fill,
          shape: CircleBorder(side: BorderSide(color: border, width: 1)),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: widget.onTap,
            child: SizedBox.square(
              dimension: widget.size,
              child: Center(
                child: widget.child ??
                    Icon(widget.icon, size: widget.iconSize, color: fg),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _FlowStorageMeter extends StatelessWidget {
  const _FlowStorageMeter({
    required this.isDark,
    required this.dlMb,
    required this.cacheMb,
    required this.dlFrac,
    required this.cacheFrac,
    required this.formatsSummary,
    required this.onClearCache,
    this.batch,
  });

  final bool isDark;
  final double dlMb;
  final double cacheMb;
  final double dlFrac;
  final double cacheFrac;
  final String formatsSummary;
  final VoidCallback onClearCache;
  final BatchDownloadState? batch;

  @override
  Widget build(BuildContext context) {
    final ink = isDark ? const Color(0xFFFFFFFF) : const Color(0xFF141416);
    final inkSoft = ink.withValues(alpha: isDark ? 0.56 : 0.60);
    final inkMute = ink.withValues(alpha: isDark ? 0.40 : 0.46);
    final trackColor = ink.withValues(alpha: 0.08);
    final dlColor = ink;
    final cacheColor = ink.withValues(alpha: isDark ? 0.34 : 0.28);
    final hairline = ink.withValues(alpha: isDark ? 0.10 : 0.11);
    final showBatch =
        batch != null && batch!.targetId == '__redownload_all__';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          key: const ValueKey('flow_storage_bar_track'),
          height: 4,
          decoration: BoxDecoration(
            color: trackColor,
            borderRadius: BorderRadius.circular(999),
          ),
          clipBehavior: Clip.antiAlias,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (dlFrac > 0)
                Expanded(
                  flex: (dlFrac * 1000).round().clamp(1, 1000),
                  child: ColoredBox(
                    key: const ValueKey('flow_storage_bar_dl_segment'),
                    color: dlColor,
                  ),
                ),
              if (cacheFrac > 0)
                Expanded(
                  flex: (cacheFrac * 1000).round().clamp(1, 1000),
                  child: ColoredBox(
                    key: const ValueKey('flow_storage_bar_cache_segment'),
                    color: cacheColor,
                  ),
                ),
              if (1.0 - dlFrac - cacheFrac > 0.002)
                Expanded(
                  flex: ((1.0 - dlFrac - cacheFrac) * 1000)
                      .round()
                      .clamp(1, 1000),
                  child: const SizedBox.shrink(),
                ),
            ],
          ),
        ),
        const SizedBox(height: 9),
        Wrap(
          spacing: 14,
          runSpacing: 6,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Wrap(
              spacing: 16,
              runSpacing: 4,
              children: [
                _StorageDotLabel(
                  color: dlColor,
                  label:
                      '${tr('Baixado')}: ${decimal(dlMb, dlMb < 10 ? 1 : 0)} ${tr('MB')}',
                  isFlow: true,
                  isDark: isDark,
                ),
                _StorageDotLabel(
                  color: cacheColor,
                  label:
                      '${tr('Cache')}: ${decimal(cacheMb, cacheMb < 10 ? 1 : 0)} ${tr('MB')}',
                  isFlow: true,
                  isDark: isDark,
                ),
              ],
            ),
            if (cacheMb > 0)
              _FlowTextActionLink(
                key: const ValueKey('flow_downloads_clear_cache'),
                label: _clearCacheLabel(),
                onTap: onClearCache,
                ink: ink,
                inkSoft: inkSoft,
              )
            else
              Text(
                '${tr('Formato')}: $formatsSummary',
                style: TextStyle(
                  fontSize: 11.5,
                  color: inkMute,
                  fontWeight: FontWeight.w500,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
          ],
        ),
        if (showBatch) ...[
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Text(
                  '${tr('Baixando de novo…')} ${batch!.done}/${batch!.total}',
                  style: TextStyle(
                    fontSize: 11.8,
                    color: ink,
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              const SizedBox(
                width: 16,
                height: 16,
                child: PolyLiquidLoader(size: 16),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: batch!.progress,
              minHeight: 4,
              backgroundColor: trackColor,
              valueColor: AlwaysStoppedAnimation<Color>(ink),
            ),
          ),
        ],
        const SizedBox(height: 16),
        Divider(height: 1, thickness: 1, color: hairline),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Desktop Variant 2: «Storage Deck + Formatos» (inline inside DesktopShell pane)
// ─────────────────────────────────────────────────────────────────────────────

class DesktopDownloadsView extends StatefulWidget {
  const DesktopDownloadsView({super.key, this.nav});

  final DesktopNavController? nav;

  @override
  State<DesktopDownloadsView> createState() => _DesktopDownloadsViewState();
}

class _DesktopDownloadsViewState extends State<DesktopDownloadsView> {
  List<Track> _tracks = const [];
  Map<String, ({String format, int bytes})> _meta = const {};
  bool _loading = true;
  bool _syncingFolder = false;
  int _dlCount = 0;
  double _dlMb = 0.0;
  double _cacheMb = 0.0;
  String _folderPath = 'Music/Waveform';
  final Set<String> _redownloadingKeys = <String>{};

  StreamSubscription<MediaItem?>? _mediaSub;
  String? _playingUrl;

  @override
  void initState() {
    super.initState();
    downloadsVersion.addListener(_reload);
    widget.nav?.addListener(_onNavChanged);
    _bindAudio();
    _loadPath();
    _reload();
  }

  void _bindAudio() {
    try {
      _playingUrl = audio.mediaItem.valueOrNull?.id;
      _mediaSub = audio.mediaItem.listen((item) {
        if (!mounted) return;
        final next = item?.id;
        if (next != _playingUrl) setState(() => _playingUrl = next);
      });
    } catch (_) {}
  }

  void _onNavChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    downloadsVersion.removeListener(_reload);
    widget.nav?.removeListener(_onNavChanged);
    _mediaSub?.cancel();
    super.dispose();
  }

  Future<void> _loadPath() async {
    final p = await getMusicFolderDisplayPath();
    if (mounted) setState(() => _folderPath = p);
  }

  Future<void> _reload() async {
    try {
      final results = await Future.wait<dynamic>([
        OfflineManager.instance.getDownloadedTracks(),
        downloadsSize(),
        cacheSize(),
      ]);
      final list = results[0] as List<Track>;
      final (dn, dmb) = results[1] as (int, double);
      final (_, cmb) = results[2] as (int, double);
      final meta = await inspectOfflineTracksMeta(list);
      if (!mounted) return;
      setState(() {
        _tracks = list;
        _meta = meta;
        _dlCount = list.isNotEmpty ? list.length : dn;
        _dlMb = dmb;
        _cacheMb = cmb;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _openFolder() async {
    if (_syncingFolder) return;
    setState(() => _syncingFolder = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final opened = await openMusicFolder(_tracks);
      if (mounted && opened != null) {
        messenger.showSnackBar(
          SnackBar(content: Text(tr('Pasta aberta: {p}').replaceAll('{p}', opened))),
        );
      }
    } finally {
      if (mounted) setState(() => _syncingFolder = false);
    }
  }

  Future<void> _redownloadOne(Track t) async {
    final key = '${t.source}:${t.id}';
    if (!_redownloadingKeys.add(key)) return;
    setState(() {});
    try {
      await OfflineManager.instance.redownloadTrack(context, t);
    } finally {
      _redownloadingKeys.remove(key);
      if (mounted) setState(() {});
    }
  }

  Future<void> _removeOne(Track t) async {
    if (!await showPolyConfirmDialog(
      context,
      title: tr('Remover o download?'),
      message: tr('A faixa «{t}» continuará na biblioteca, mas não tocará sem internet.')
          .replaceAll('{t}', t.title),
    )) {
      return;
    }
    try {
      await removeTrackDownload(t);
    } catch (_) {
    } finally {
      downloadsVersion.value++;
    }
  }

  Future<void> _clearAll() async {
    if (!await showPolyConfirmDialog(
      context,
      title: tr('Excluir todas as faixas baixadas?'),
      message: tr('As faixas continuarão nas curtidas e playlists, mas não tocarão sem internet.'),
    )) {
      return;
    }
    try {
      await clearDownloads();
    } catch (_) {}
    try {
      await clearOfflineIndex();
    } catch (_) {}
    try {
      await clearMusicFolder();
    } catch (_) {}
    try {
      await setSetting(key: 'flutter_downloads_v1', value: '');
    } catch (_) {}
    OfflineManager.instance.resetForAccountSwitch();
    downloadsVersion.value++;
  }

  Future<void> _clearCache() async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (!await showPolyConfirmDialog(
      context,
      title: tr('Limpar o cache?'),
      message: tr('As faixas ouvidas salvas no cache serão excluídas do dispositivo.'),
    )) {
      return;
    }
    try {
      await clearCache();
    } catch (_) {}
    await _reload();
    if (mounted) {
      messenger?.showSnackBar(SnackBar(content: Text(tr('Cache limpo'))));
    }
  }

  String _formatsSummary() {
    final fmts = <String>{
      for (final m in _meta.values) m.format,
    }.toList()
      ..sort();
    if (fmts.isEmpty) return 'M4A / MP3';
    return fmts.join(' / ');
  }

  Widget _buildFlowDesktopDownloads(
    BuildContext context, {
    required List<Track> filtered,
    required double dlFrac,
    required double cacheFrac,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? const Color(0xFFFFFFFF) : const Color(0xFF141416);
    final inkSoft = ink.withValues(alpha: isDark ? 0.56 : 0.60);
    final inkMute = ink.withValues(alpha: isDark ? 0.40 : 0.46);
    final hairline = ink.withValues(alpha: isDark ? 0.12 : 0.12);
    final formats = _formatsSummary();
    final trackCountLabel =
        '$_dlCount ${plural(_dlCount, 'faixa', 'faixas', 'track', 'tracks')}';

    return LayoutBuilder(
      builder: (context, constraints) {
        final compactHeader = constraints.maxWidth < 680;
        final hPad = compactHeader ? 22.0 : 34.0;

        return CustomScrollView(
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(hPad, 14, hPad, 16),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (widget.nav != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 14),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: InkWell(
                            borderRadius: BorderRadius.circular(999),
                            hoverColor: ink.withValues(alpha: 0.06),
                            onTap: () {
                              tick();
                              widget.nav!.selectTab(DesktopNavTab.library);
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 5,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.arrow_back_rounded,
                                    size: 16,
                                    color: inkSoft,
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    tr('Biblioteca'),
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                      color: inkSoft,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),

                    // Unboxed Editorial Flow Header (Matrix #000000 / Paper #F4F3EE)
                    Wrap(
                      key: const ValueKey('flow_desktop_downloads_header'),
                      spacing: 16,
                      runSpacing: 14,
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.end,
                      children: [
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: compactHeader
                                ? constraints.maxWidth - hPad * 2
                                : (constraints.maxWidth - hPad * 2 - 260)
                                    .clamp(240.0, 760.0),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                _downloadsEyebrow(formats),
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 1.45,
                                  color: inkMute,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 5),
                              Wrap(
                                spacing: 10,
                                runSpacing: 4,
                                crossAxisAlignment: WrapCrossAlignment.end,
                                children: [
                                  Text(
                                    tr('Baixados'),
                                    style: TextStyle(
                                      fontSize: compactHeader ? 26 : 32,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: -1.0,
                                      height: 1.06,
                                      color: ink,
                                    ),
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 3),
                                    child: Text(
                                      trackCountLabel,
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w500,
                                        color: inkSoft,
                                        fontFeatures: const [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              _FlowFolderLink(
                                path: _folderPath,
                                onTap: _syncingFolder ? null : _openFolder,
                                ink: ink,
                                inkSoft: inkSoft,
                              ),
                            ],
                          ),
                        ),
                        ValueListenableBuilder<BatchDownloadState?>(
                          valueListenable: OfflineManager.instance.batch,
                          builder: (_, batch, _) {
                            final running = batch != null &&
                                batch.targetId == '__redownload_all__';
                            return Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                if (_tracks.isNotEmpty) ...[
                                  _FlowPrimaryPillButton(
                                    key: const ValueKey(
                                      'flow_downloads_play_btn',
                                    ),
                                    label: tr('Ouvir'),
                                    icon: Icons.play_arrow_rounded,
                                    isDark: isDark,
                                    onTap: () {
                                      tick();
                                      audio.playList(_tracks, 0, shuffle: false);
                                    },
                                  ),
                                  _FlowGhostIconButton(
                                    key: const ValueKey(
                                      'flow_downloads_shuffle_btn',
                                    ),
                                    tooltip: tr('Embaralhar'),
                                    icon: Icons.shuffle_rounded,
                                    isDark: isDark,
                                    onTap: () {
                                      tick();
                                      audio.playList(_tracks, 0, shuffle: true);
                                    },
                                  ),
                                ],
                                _FlowGhostIconButton(
                                  key: const ValueKey(
                                    'flow_downloads_folder_btn',
                                  ),
                                  tooltip: tr('Abrir pasta'),
                                  isDark: isDark,
                                  onTap: _syncingFolder ? null : _openFolder,
                                  icon: _syncingFolder
                                      ? null
                                      : Icons.folder_open_rounded,
                                  child: _syncingFolder
                                      ? const SizedBox(
                                          width: 15,
                                          height: 15,
                                          child: PolyLiquidLoader(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : null,
                                ),
                                if (_tracks.isNotEmpty) ...[
                                  _FlowGhostIconButton(
                                    key: const ValueKey(
                                      'flow_downloads_redownload_btn',
                                    ),
                                    tooltip: running
                                        ? '${tr('Cancelar')} (${batch.done}/${batch.total})'
                                        : tr('Baixar tudo de novo'),
                                    icon: running
                                        ? Icons.close_rounded
                                        : Icons.refresh_rounded,
                                    isDark: isDark,
                                    onTap: running
                                        ? () => OfflineManager.instance
                                            .cancelBatch()
                                        : () => OfflineManager.instance
                                            .redownloadAll(context),
                                  ),
                                  _FlowGhostIconButton(
                                    key: const ValueKey(
                                      'flow_downloads_clear_btn',
                                    ),
                                    tooltip: tr('Excluir tudo'),
                                    icon: Icons.delete_outline_rounded,
                                    isDark: isDark,
                                    onTap: _clearAll,
                                  ),
                                ],
                              ],
                            );
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),

                    // Sleek 4px Monochrome Storage Bar + Tabular Legend + 1px Hairline Divider
                    ValueListenableBuilder<BatchDownloadState?>(
                      valueListenable: OfflineManager.instance.batch,
                      builder: (_, batch, _) => _FlowStorageMeter(
                        isDark: isDark,
                        dlMb: _dlMb,
                        cacheMb: _cacheMb,
                        dlFrac: dlFrac,
                        cacheFrac: cacheFrac,
                        formatsSummary: formats,
                        onClearCache: _clearCache,
                        batch: batch,
                      ),
                    ),
                    const SizedBox(height: 14),
                      const AutoDownloadControlPanel(),
                  ],
                ),
              ),
            ),

            if (_loading)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: SizedBox.square(
                    dimension: 34,
                    child: PolyLiquidLoader(size: 34),
                  ),
                ),
              )
            else if (filtered.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(28),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 52,
                          height: 52,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(color: hairline, width: 1),
                          ),
                          alignment: Alignment.center,
                          child: Icon(
                            _tracks.isEmpty
                                ? Icons.download_for_offline_outlined
                                : Icons.search_off_rounded,
                            size: 24,
                            color: inkMute,
                          ),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          _tracks.isEmpty
                              ? tr('Ainda não há faixas baixadas')
                              : tr('Nada encontrado'),
                          style: TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.25,
                            color: ink,
                          ),
                        ),
                        if (_tracks.isEmpty) ...[
                          const SizedBox(height: 6),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 420),
                            child: Text(
                              tr('Clique em «Baixar» no menu de qualquer faixa ou playlist — os arquivos aparecerão aqui e na pasta Music/Waveform'),
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12.4,
                                height: 1.45,
                                color: inkSoft,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              )
            else
              SliverPadding(
                padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 28),
                sliver: SliverList.builder(
                  itemCount: filtered.length,
                  itemBuilder: (context, i) {
                    final t = filtered[i];
                    final key = '${t.source}:${t.id}';
                    final meta = _meta[key];
                    final active = _playingUrl != null && _playingUrl == t.url;
                    final busy = _redownloadingKeys.contains(key);
                    return _DesktopDownloadTrackRow(
                      index: i,
                      track: t,
                      meta: meta,
                      active: active,
                      busy: busy,
                      isFlow: true,
                      showBottomHairline: i < filtered.length - 1,
                      onPlay: () => audio.playList(filtered, i, shuffle: false),
                      onRedownload: () => _redownloadOne(t),
                      onRemove: () => _removeOne(t),
                    );
                  },
                ),
              ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final ts = Theme.of(context).textTheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final rawQ = widget.nav?.searchQuery.trim() ?? '';
    final q = rawQ.toLowerCase();
    final filtered = q.isEmpty
        ? _tracks
        : [
            for (final t in _tracks)
              if (t.title.toLowerCase().contains(q) || t.artist.toLowerCase().contains(q)) t,
          ];

    final totalUsed = (_dlMb + _cacheMb).clamp(0.01, double.infinity);
    final budget = totalUsed > 512 ? totalUsed * 1.15 : 512.0;
    var dlFrac = (_dlMb / budget).clamp(0.0, 1.0);
    if (_dlMb > 0 && dlFrac < 0.03) dlFrac = 0.03;
    var cacheFrac = (_cacheMb / budget).clamp(0.0, (1.0 - dlFrac).clamp(0.0, 1.0));
    if (_cacheMb > 0 && cacheFrac < 0.03 && dlFrac < 0.94) cacheFrac = 0.03;

    if (isFlowSurfacePreset()) {
      return _buildFlowDesktopDownloads(
        context,
        filtered: filtered,
        dlFrac: dlFrac,
        cacheFrac: cacheFrac,
      );
    }

    final deckGradient = LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: isDark
          ? [
              Color.lerp(
                cs.surfaceContainerHighest.withValues(alpha: 0.56),
                cs.primary.withValues(alpha: 0.22),
                0.32,
              )!,
              cs.surfaceContainerHigh.withValues(alpha: 0.48),
              cs.surfaceContainer.withValues(alpha: 0.44),
            ]
          : [
              Color.lerp(cs.surfaceContainerHigh, cs.primaryContainer, 0.26)!,
              cs.surfaceContainerHigh,
              cs.surfaceContainer,
            ],
    );
    final deckBorder = isDark
        ? Colors.white.withValues(alpha: 0.14)
        : cs.outlineVariant.withValues(alpha: 0.65);

    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(22, 12, 22, 16),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (widget.nav != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(999),
                        onTap: () => widget.nav!.selectTab(DesktopNavTab.library),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.arrow_back_rounded, size: 18, color: cs.onSurfaceVariant),
                              const SizedBox(width: 6),
                              Text(
                                tr('Biblioteca'),
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),

                // Storage Deck Glass Card (Variant 2 — elevated luminous surface)
                Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(22),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: isDark ? 0.20 : 0.08),
                        blurRadius: 22,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(22),
                    child: BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                      child: Container(
                        padding: const EdgeInsets.all(18),
                        decoration: BoxDecoration(
                          gradient: deckGradient,
                          borderRadius: BorderRadius.circular(22),
                          border: Border.all(color: deckBorder, width: 1),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                Container(
                                  width: 48,
                                  height: 48,
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(15),
                                    color: cs.primary.withValues(alpha: isDark ? 0.16 : 0.14),
                                    border: Border.all(
                                      color: cs.primary.withValues(alpha: isDark ? 0.30 : 0.24),
                                    ),
                                  ),
                                  child: Icon(
                                    Icons.folder_special_rounded,
                                    color: cs.primary,
                                    size: 24,
                                  ),
                                ),
                                const SizedBox(width: 14),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        '${tr('Baixados')} · $_dlCount ${plural(_dlCount, 'faixa', 'faixas', 'track', 'tracks')}',
                                        style: ts.titleLarge?.copyWith(
                                          fontWeight: FontWeight.w800,
                                          letterSpacing: -0.3,
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      const SizedBox(height: 3),
                                      InkWell(
                                        borderRadius: BorderRadius.circular(6),
                                        onTap: _syncingFolder ? null : _openFolder,
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Flexible(
                                              child: Text(
                                                _folderPath,
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  color: cs.primary.withValues(alpha: 0.92),
                                                  fontWeight: FontWeight.w500,
                                                ),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                            const SizedBox(width: 4),
                                            Icon(
                                              Icons.open_in_new_rounded,
                                              size: 13,
                                              color: cs.primary.withValues(alpha: 0.85),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 12),
                                ValueListenableBuilder<BatchDownloadState?>(
                                  valueListenable: OfflineManager.instance.batch,
                                  builder: (_, batch, _) {
                                    final running = batch != null &&
                                        batch.targetId == '__redownload_all__';
                                    return Wrap(
                                      spacing: 6,
                                      runSpacing: 6,
                                      crossAxisAlignment: WrapCrossAlignment.center,
                                      children: [
                                        if (_tracks.isNotEmpty) ...[
                                          Tooltip(
                                            message: tr('Ouvir'),
                                            child: IconButton.filled(
                                              onPressed: () =>
                                                  audio.playList(_tracks, 0, shuffle: false),
                                              icon: const Icon(Icons.play_arrow_rounded, size: 22),
                                            ),
                                          ),
                                          Tooltip(
                                            message: tr('Embaralhar'),
                                            child: IconButton.filledTonal(
                                              onPressed: () =>
                                                  audio.playList(_tracks, 0, shuffle: true),
                                              icon: const Icon(Icons.shuffle_rounded, size: 19),
                                            ),
                                          ),
                                        ],
                                        Tooltip(
                                          message: tr('Abrir pasta'),
                                          child: IconButton.filledTonal(
                                            onPressed: _syncingFolder ? null : _openFolder,
                                            icon: _syncingFolder
                                                ? const SizedBox(
                                                    width: 16,
                                                    height: 16,
                                                    child: PolyLiquidLoader(strokeWidth: 2),
                                                  )
                                                : const Icon(Icons.folder_open_rounded, size: 19),
                                          ),
                                        ),
                                        if (_tracks.isNotEmpty) ...[
                                          Tooltip(
                                            message: running
                                                ? '${tr('Cancelar')} (${batch.done}/${batch.total})'
                                                : tr('Baixar tudo de novo'),
                                            child: IconButton.filledTonal(
                                              onPressed: running
                                                  ? () => OfflineManager.instance.cancelBatch()
                                                  : () => OfflineManager.instance.redownloadAll(context),
                                              icon: Icon(
                                                running ? Icons.close_rounded : Icons.refresh_rounded,
                                                size: 19,
                                              ),
                                            ),
                                          ),
                                          Tooltip(
                                            message: tr('Excluir tudo'),
                                            child: IconButton.filledTonal(
                                              onPressed: _clearAll,
                                              icon: const Icon(Icons.delete_sweep_outlined, size: 19),
                                            ),
                                          ),
                                        ],
                                      ],
                                    );
                                  },
                                ),
                              ],
                            ),
                            const SizedBox(height: 14),

                            // Dual-segment storage visualization bar
                            Container(
                              height: 8,
                              decoration: BoxDecoration(
                                color: cs.onSurface.withValues(alpha: isDark ? 0.11 : 0.09),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  if (dlFrac > 0)
                                    Expanded(
                                      flex: (dlFrac * 1000).round().clamp(1, 1000),
                                      child: ColoredBox(color: cs.primary),
                                    ),
                                  if (cacheFrac > 0)
                                    Expanded(
                                      flex: (cacheFrac * 1000).round().clamp(1, 1000),
                                      child: ColoredBox(
                                        color: cs.tertiary.withValues(alpha: 0.72),
                                      ),
                                    ),
                                  if (1.0 - dlFrac - cacheFrac > 0.002)
                                    Expanded(
                                      flex: ((1.0 - dlFrac - cacheFrac) * 1000)
                                          .round()
                                          .clamp(1, 1000),
                                      child: const SizedBox.shrink(),
                                    ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 9),
                            Wrap(
                              spacing: 14,
                              runSpacing: 4,
                              alignment: WrapAlignment.spaceBetween,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Wrap(
                                  spacing: 14,
                                  runSpacing: 4,
                                  children: [
                                    _StorageDotLabel(
                                      color: cs.primary,
                                      label:
                                          '${tr('Baixado')}: ${decimal(_dlMb, _dlMb < 10 ? 1 : 0)} ${tr('MB')}',
                                    ),
                                    _StorageDotLabel(
                                      color: cs.tertiary.withValues(alpha: 0.75),
                                      label:
                                          '${tr('Cache')}: ${decimal(_cacheMb, _cacheMb < 10 ? 1 : 0)} ${tr('MB')}',
                                    ),
                                  ],
                                ),
                                Text(
                                  '${tr('Formato')}: ${_formatsSummary()}',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: cs.onSurfaceVariant.withValues(alpha: 0.8),
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ],
                            ),

                            // Live batch redownload progress bar
                            ValueListenableBuilder<BatchDownloadState?>(
                              valueListenable: OfflineManager.instance.batch,
                              builder: (_, batch, _) {
                                if (batch == null ||
                                    batch.targetId != '__redownload_all__') {
                                  return const SizedBox.shrink();
                                }
                                return Padding(
                                  padding: const EdgeInsets.only(top: 12),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        '${tr('Baixando de novo…')} ${batch.done}/${batch.total}',
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: cs.primary,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      const SizedBox(height: 6),
                                      ClipRRect(
                                        borderRadius: BorderRadius.circular(999),
                                        child: LinearProgressIndicator(value: batch.progress),
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                  const AutoDownloadControlPanel(),
              ],
            ),
          ),
        ),

        if (_loading)
          const SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: SizedBox.square(
                dimension: 34,
                child: PolyLiquidLoader(size: 34),
              ),
            ),
          )
        else if (filtered.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      _tracks.isEmpty
                          ? Icons.download_for_offline_outlined
                          : Icons.search_off_rounded,
                      size: 48,
                      color: cs.onSurfaceVariant.withValues(alpha: 0.7),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      _tracks.isEmpty
                          ? tr('Ainda não há faixas baixadas')
                          : tr('Nada encontrado'),
                      style: ts.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    if (_tracks.isEmpty) ...[
                      const SizedBox(height: 6),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 420),
                        child: Text(
                          tr('Clique em «Baixar» no menu de qualquer faixa ou playlist — os arquivos aparecerão aqui e na pasta Music/Waveform'),
                          textAlign: TextAlign.center,
                          style: ts.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 28),
            sliver: SliverList.builder(
              itemCount: filtered.length,
              itemBuilder: (context, i) {
                final t = filtered[i];
                final key = '${t.source}:${t.id}';
                final meta = _meta[key];
                final active = _playingUrl != null && _playingUrl == t.url;
                final busy = _redownloadingKeys.contains(key);
                return _DesktopDownloadTrackRow(
                  index: i,
                  track: t,
                  meta: meta,
                  active: active,
                  busy: busy,
                  onPlay: () => audio.playList(filtered, i, shuffle: false),
                  onRedownload: () => _redownloadOne(t),
                  onRemove: () => _removeOne(t),
                );
              },
            ),
          ),
      ],
    );
  }
}

class _StorageDotLabel extends StatelessWidget {
  const _StorageDotLabel({
    required this.color,
    required this.label,
    this.isFlow = false,
    this.isDark = true,
  });

  final Color color;
  final String label;
  final bool isFlow;
  final bool isDark;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final ink = isDark ? const Color(0xFFFFFFFF) : const Color(0xFF141416);
    final textColor = isFlow
        ? ink.withValues(alpha: isDark ? 0.60 : 0.64)
        : cs.onSurfaceVariant.withValues(alpha: 0.85);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: isFlow ? 7 : 8,
          height: isFlow ? 7 : 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            color: textColor,
            fontWeight: FontWeight.w500,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}

class _DesktopDownloadTrackRow extends StatefulWidget {
  const _DesktopDownloadTrackRow({
    required this.index,
    required this.track,
    required this.meta,
    required this.active,
    required this.busy,
    required this.onPlay,
    required this.onRedownload,
    required this.onRemove,
    this.isFlow = false,
    this.showBottomHairline = false,
  });

  final int index;
  final Track track;
  final ({String format, int bytes})? meta;
  final bool active;
  final bool busy;
  final VoidCallback onPlay;
  final VoidCallback onRedownload;
  final VoidCallback onRemove;
  final bool isFlow;
  final bool showBottomHairline;

  @override
  State<_DesktopDownloadTrackRow> createState() => _DesktopDownloadTrackRowState();
}

class _DesktopDownloadTrackRowState extends State<_DesktopDownloadTrackRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final dur = _fmtTrackDur(widget.track.durationSec);

    if (widget.isFlow) {
      final ink = isDark ? const Color(0xFFFFFFFF) : const Color(0xFF141416);
      final inkSoft = ink.withValues(alpha: isDark ? 0.56 : 0.60);
      final inkMute = ink.withValues(alpha: isDark ? 0.40 : 0.46);
      return MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: FlowTrackRowHighlight(
          active: widget.active,
          hovered: _hovered,
          radius: 8,
          showBottomHairline: widget.showBottomHairline,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              hoverColor: Colors.transparent,
              onTap: widget.onPlay,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                child: Row(
                  children: [
                    SizedBox(
                      width: 28,
                      child: Center(
                        child: _hovered
                            ? Icon(
                                Icons.play_arrow_rounded,
                                size: 18,
                                color: ink,
                              )
                            : widget.active
                                ? Icon(
                                    Icons.graphic_eq_rounded,
                                    size: 16,
                                    color: ink,
                                  )
                                : Text(
                                    '${widget.index + 1}',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w500,
                                      color: inkMute,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    _trackCoverThumb(
                      widget.track,
                      cs,
                      size: 42,
                      radius: 7,
                      isFlow: true,
                      isDark: isDark,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            widget.track.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13.6,
                              fontWeight: widget.active
                                  ? FontWeight.w800
                                  : FontWeight.w600,
                              color: ink,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            widget.track.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: inkSoft,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (widget.meta != null) ...[
                      const SizedBox(width: 10),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2.5,
                        ),
                        decoration: BoxDecoration(
                          color: ink.withValues(alpha: isDark ? 0.035 : 0.03),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: ink.withValues(alpha: isDark ? 0.14 : 0.14),
                            width: 1,
                          ),
                        ),
                        child: Text(
                          '${widget.meta!.format} · ${_fmtBytesMb(widget.meta!.bytes)}',
                          style: TextStyle(
                            fontSize: 10.8,
                            fontWeight: FontWeight.w600,
                            color: inkSoft,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ],
                    if (dur.isNotEmpty) ...[
                      const SizedBox(width: 12),
                      SizedBox(
                        width: 42,
                        child: Text(
                          dur,
                          textAlign: TextAlign.right,
                          style: TextStyle(
                            fontSize: 12,
                            color: widget.active ? ink : inkSoft,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(width: 8),
                    AnimatedOpacity(
                      duration: const Duration(milliseconds: 130),
                      opacity: (_hovered || widget.busy) ? 1.0 : 0.42,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: tr('Baixar de novo'),
                            visualDensity: VisualDensity.compact,
                            style: IconButton.styleFrom(
                              foregroundColor: inkSoft,
                              hoverColor: ink.withValues(alpha: 0.07),
                            ),
                            onPressed: widget.busy ? null : widget.onRedownload,
                            icon: widget.busy
                                ? const SizedBox(
                                    width: 15,
                                    height: 15,
                                    child: PolyLiquidLoader(strokeWidth: 2),
                                  )
                                : Icon(
                                    Icons.refresh_rounded,
                                    size: 17,
                                    color: inkSoft,
                                  ),
                          ),
                          IconButton(
                            tooltip: tr('Remover download'),
                            visualDensity: VisualDensity.compact,
                            style: IconButton.styleFrom(
                              foregroundColor: inkMute,
                              hoverColor: ink.withValues(alpha: 0.07),
                            ),
                            onPressed: widget.busy ? null : widget.onRemove,
                            icon: Icon(
                              Icons.delete_outline_rounded,
                              size: 17,
                              color: inkMute,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    final bg = widget.active
        ? cs.primary.withValues(alpha: 0.12)
        : (_hovered ? cs.onSurface.withValues(alpha: 0.055) : Colors.transparent);

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(13),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: widget.onPlay,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            child: Row(
              children: [
                SizedBox(
                  width: 28,
                  child: Center(
                    child: (widget.active || _hovered)
                        ? Icon(Icons.play_arrow_rounded, size: 18, color: cs.primary)
                        : Text(
                            '${widget.index + 1}',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: cs.onSurfaceVariant.withValues(alpha: 0.65),
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                  ),
                ),
                const SizedBox(width: 8),
                _trackCoverThumb(widget.track, cs, size: 42, radius: 9),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        widget.track.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: widget.active ? cs.primary : cs.onSurface,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        widget.track.artist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: cs.onSurfaceVariant.withValues(alpha: 0.8),
                        ),
                      ),
                    ],
                  ),
                ),
                if (widget.meta != null) ...[
                  const SizedBox(width: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                    decoration: BoxDecoration(
                      color: cs.onSurface.withValues(alpha: 0.06),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: cs.onSurface.withValues(alpha: 0.07)),
                    ),
                    child: Text(
                      '${widget.meta!.format} · ${_fmtBytesMb(widget.meta!.bytes)}',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: cs.onSurfaceVariant,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ],
                if (dur.isNotEmpty) ...[
                  const SizedBox(width: 12),
                  SizedBox(
                    width: 42,
                    child: Text(
                      dur,
                      textAlign: TextAlign.right,
                      style: TextStyle(
                        fontSize: 12,
                        color: cs.onSurfaceVariant.withValues(alpha: 0.72),
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ],
                const SizedBox(width: 8),
                AnimatedOpacity(
                  duration: const Duration(milliseconds: 130),
                  opacity: (_hovered || widget.busy) ? 1.0 : 0.45,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: tr('Baixar de novo'),
                        visualDensity: VisualDensity.compact,
                        onPressed: widget.busy ? null : widget.onRedownload,
                        icon: widget.busy
                            ? const SizedBox(
                                width: 15,
                                height: 15,
                                child: PolyLiquidLoader(strokeWidth: 2),
                              )
                            : const Icon(Icons.refresh_rounded, size: 18),
                      ),
                      IconButton(
                        tooltip: tr('Remover download'),
                        visualDensity: VisualDensity.compact,
                        onPressed: widget.busy ? null : widget.onRemove,
                        icon: Icon(
                          Icons.delete_outline_rounded,
                          size: 18,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// Standalone route around [DesktopDownloadsView].

class DownloadsPage extends StatelessWidget {
  const DownloadsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final isFlow = isFlowSurfacePreset();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final flowBg = isDark ? const Color(0xFF000000) : const Color(0xFFF4F3EE);
    return DesktopWindowFrame(
      child: Scaffold(
        backgroundColor: isFlow ? flowBg : null,
        appBar: AppBar(
          backgroundColor: isFlow ? flowBg : null,
          surfaceTintColor: Colors.transparent,
          scrolledUnderElevation: 0,
          toolbarHeight: 56,
          title: Text(tr('Baixados')),
          actions: const [SizedBox(width: 138)],
        ),
        body: const DesktopDownloadsView(),
      ),
    );
  }
}
