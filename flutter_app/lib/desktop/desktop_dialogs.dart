import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import '../poly_liquid_loader.dart' show PolyLiquidLoader;
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart'
    show AndroidEqualizer, AndroidEqualizerParameters;

import '../art.dart' show artImage;
import '../audio.dart' show PolyAudioHandler;
import '../eq_ui.dart' show PolyEqualizerPanel;
import '../i18n.dart' show tr;
import '../library_page.dart' show playlistsVersion, tracksWord;
import '../main.dart' show audio;
import '../offline_manager.dart' show OfflineManager;
import '../poly_minimal_icons.dart' show PolyIconKind, PolyMinimalIcon;
import '../poly_settings_controls.dart' show PolySettingsSwitch;
import '../settings_page.dart' show tick;
import '../smart_wave.dart'
    show
        WaveBanEntry,
        refreshWaveState,
        setWaveCharacter,
        setWaveDurationFilter,
        setWaveMood,
        setWaveShowStreak,
        shakeSmartWave,
        smartWave,
        spotifyTrackIds,
        unbanWaveArtist,
        waveBans,
        waveCharacter,
        waveDurationFilter,
        waveListenedCount,
        waveMood,
        waveShowStreak,
        waveStreak;
import '../wave_taste_picker.dart'
    show WaveFollowedArtistsPreview, showWaveTastePickerDialog;
import '../src/rust/api/core.dart' show Track;
import '../album_page.dart' show forgetSpotifyPlaylist;
import '../spotify_mode.dart' show spotifyActive, spotifyLibrary;
import '../src/rust/api/spotify.dart' show SpotifyItem, spotifyAddToPlaylist;
import '../src/rust/api/library.dart'
    show
        FollowedArtist,
        PlaylistInfo,
        addTracksToPlaylist,
        createPlaylist,
        followed,
        playlists;
import '../theme.dart' show isFlowSurfacePreset;
import '../tile_order.dart' show TileOrder;
import '../wave_sheet.dart' show StreakFireIcon, waveCharLabel, waveMoodLabel;
import 'desktop_search_and_detail_views.dart' show createOnSpotify;
import 'desktop_theme_tokens.dart' show DesktopTokens;

PolyAudioHandler? _safeAudio() {
  try {
    return audio;
  } catch (_) {
    return null;
  }
}

/// Solid Material 3 dark container [ThemeData] override for desktop dialogs
/// so cards, fields, chips, and list tiles stay 100% opaque under `glassTheme`.
ThemeData desktopSolidDialogTheme(BuildContext context) {
  final base = Theme.of(context);
  final cs = base.colorScheme;
  final sLowest = DesktopTokens.solidSurfaceLowest(context);
  final sLow = DesktopTokens.solidSurfaceLow(context);
  final sMid = DesktopTokens.solidSurface(context);
  final sHigh = DesktopTokens.solidSurfaceHigh(context);
  final sHighest = DesktopTokens.solidSurfaceHighest(context);
  return base.copyWith(
    colorScheme: cs.copyWith(
      surface: DesktopTokens.dialogSurface(context),
      surfaceContainerLowest: sLowest,
      surfaceContainerLow: sLow,
      surfaceContainer: sMid,
      surfaceContainerHigh: sHigh,
      surfaceContainerHighest: sHighest,
      primaryContainer: cs.primaryContainer.withValues(alpha: 1.0),
      secondaryContainer: cs.secondaryContainer.withValues(alpha: 1.0),
      tertiaryContainer: cs.tertiaryContainer.withValues(alpha: 1.0),
      errorContainer: cs.errorContainer.withValues(alpha: 1.0),
      outlineVariant: cs.outlineVariant.withValues(alpha: 1.0),
    ),
    cardTheme: base.cardTheme.copyWith(
      color: sMid,
      elevation: 0,
    ),
    dialogTheme: base.dialogTheme.copyWith(
      backgroundColor: DesktopTokens.dialogSurface(context),
      surfaceTintColor: Colors.transparent,
    ),
  );
}

class _DesktopDialogFrame extends StatelessWidget {
  const _DesktopDialogFrame({
    required this.maxWidth,
    this.maxHeight,
    required this.child,
  });

  final double maxWidth;
  final double? maxHeight;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final maxH = maxHeight;
    final effectiveMaxH =
        maxH != null ? math.min(maxH, screen.height - 40) : screen.height - 40;
    return Theme(
      data: desktopSolidDialogTheme(context),
      child: Dialog(
        backgroundColor: DesktopTokens.dialogSurface(context),
        surfaceTintColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
        shape: DesktopTokens.dialogShape(context),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: math.min(maxWidth, math.max(280, screen.width - 48)),
            maxHeight: math.max(220, effectiveMaxH),
          ),
          child: child,
        ),
      ),
    );
  }
}

// ───────────────────────── Wave Settings Dialog (D.wave) ─────────────────────────

const _desktopWaveMoods = <(int, String, IconData, String, Color)>[
  (
    0,
    'Qualquer',
    Icons.auto_awesome_rounded,
    'Adapta-se ao momento e às suas curtidas',
    Color(0xFFCBBEFF),
  ),
  (
    1,
    'Triste',
    Icons.water_drop_rounded,
    'Melancolia, vocais suaves e ritmo tranquilo',
    Color(0xFF8EC5FF),
  ),
  (
    2,
    'Animado',
    Icons.bolt_rounded,
    'Ritmo acelerado, energia e batida intensa',
    Color(0xFFFFB95C),
  ),
  (
    3,
    'Calmo',
    Icons.spa_rounded,
    'Fundo aconchegante para trabalhar, ler e descansar',
    Color(0xFF7FDCA4),
  ),
  (
    4,
    'Sombrio',
    Icons.dark_mode_rounded,
    'Graves profundos, clima noturno e darkwave',
    Color(0xFFC7A4FF),
  ),
];

const _desktopWaveChars = <(int, String, IconData, String, Color)>[
  (
    0,
    'Tudo',
    Icons.all_inclusive_rounded,
    'Equilíbrio entre sucessos favoritos e novidades',
    Color(0xFFCBBEFF),
  ),
  (
    1,
    'Curtidas',
    Icons.favorite_rounded,
    'Faixas conhecidas e artistas próximos de você',
    Color(0xFFFF85A8),
  ),
  (
    2,
    'Desconhecido',
    Icons.explore_rounded,
    'Nomes novos e lançamentos raros para o seu gosto',
    Color(0xFF7FDCA4),
  ),
  (
    3,
    'Popular',
    Icons.trending_up_rounded,
    'Principais sucessos e tendências do seu gênero',
    Color(0xFFFFB95C),
  ),
];

/// Centered Material 3 Desktop dialog for configuring «Minha Onda» (`D.wave`).
Future<void> showDesktopWaveDialog(
  BuildContext context, {
  VoidCallback? onChanged,
}) async {
  try {
    unawaited(refreshWaveState());
  } catch (_) {}
  final initMood = waveMood.value;
  final initChar = waveCharacter.value;
  final initDur = waveDurationFilter.value;

  final startedInsideDialog = await showDialog<bool>(
        context: context,
        builder: (_) => const _DesktopWaveDialog(),
      ) ??
      false;

  if (waveMood.value != initMood ||
      waveCharacter.value != initChar ||
      waveDurationFilter.value != initDur) {
    onChanged?.call();
    if (!startedInsideDialog) {
      final handler = _safeAudio();
      if (handler != null && handler.isWave) {
        unawaited(handler.rebuildWaveQueue(smartWave).catchError((_) {}));
      }
    }
  }
}

class _DesktopWaveDialog extends StatefulWidget {
  const _DesktopWaveDialog();

  @override
  State<_DesktopWaveDialog> createState() => _DesktopWaveDialogState();
}

class _DesktopWaveDialogState extends State<_DesktopWaveDialog> {
  bool _startingWave = false;
  bool _shaking = false;
  List<FollowedArtist> _followedArtists = const [];

  @override
  void initState() {
    super.initState();
    unawaited(_loadFollowedPreview());
  }

  Future<void> _loadFollowedPreview() async {
    try {
      final list = await followed();
      if (mounted) setState(() => _followedArtists = list);
    } catch (_) {}
  }

  Future<void> _openTastePicker() async {
    tick();
    await showWaveTastePickerDialog(context);
    if (mounted) unawaited(_loadFollowedPreview());
  }

  Future<void> _shakeWave() async {
    if (_shaking) return;
    tick();
    setState(() => _shaking = true);
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      shakeSmartWave();
      final handler = _safeAudio();
      if (handler != null && handler.isWave) {
        unawaited(handler.rebuildWaveQueue(smartWave).catchError((_) {}));
      }
      messenger?.showSnackBar(
        SnackBar(content: Text(tr('Onda agitada — escolhendo um fluxo novo'))),
      );
    } catch (_) {
      if (mounted) {
        messenger?.showSnackBar(
          SnackBar(content: Text(tr('Não foi possível atualizar a onda — tente de novo'))),
        );
      }
    } finally {
      if (mounted) setState(() => _shaking = false);
    }
  }

  Future<void> _startWaveAndClose() async {
    if (_startingWave) return;
    tick();
    setState(() => _startingWave = true);
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      final handler = _safeAudio();
      var started = false;
      if (handler != null) {
        final list = await smartWave();
        if (!mounted) return;
        if (list.isNotEmpty) {
          await handler.playList(list, 0, more: smartWave, wave: true);
          started = true;
        }
      }
      if (mounted && nav.canPop()) nav.pop(started);
    } catch (_) {
      if (mounted) {
        setState(() => _startingWave = false);
        messenger?.showSnackBar(
          SnackBar(content: Text(tr('Não foi possível montar a onda — verifique a internet'))),
        );
      }
    }
  }

  Future<void> _resetFilters() async {
    tick();
    await setWaveMood(0);
    await setWaveCharacter(0);
  }

  Future<void> _openBansDialog() async {
    tick();
    final flow = isFlowSurfacePreset();
    await showDialog<void>(
      context: context,
      builder: (dc) {
        final isDark = Theme.of(dc).brightness == Brightness.dark;
        final bg = isDark ? const Color(0xFF000000) : const Color(0xFFF4F3EE);
        final ink = isDark ? const Color(0xFFFFFFFF) : const Color(0xFF141416);
        final ink2 = isDark ? const Color(0xFF8E95A3) : const Color(0xFF6B6B73);
        final hairline = ink.withValues(alpha: isDark ? 0.12 : 0.11);
        final inner = Padding(
          padding: const EdgeInsets.fromLTRB(22, 18, 22, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      tr('Artistas ocultos'),
                      style: Theme.of(dc).textTheme.titleLarge?.copyWith(
                            fontSize: flow ? 18 : null,
                            fontWeight: FontWeight.w800,
                            letterSpacing: flow ? -0.3 : null,
                            color: flow ? ink : null,
                          ),
                    ),
                  ),
                  IconButton(
                    tooltip: tr('Fechar'),
                    onPressed: () => Navigator.of(dc).pop(),
                    icon: Icon(
                      Icons.close_rounded,
                      size: 20,
                      color: flow ? ink2 : null,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Flexible(
                child: ValueListenableBuilder<List<WaveBanEntry>>(
                  valueListenable: waveBans,
                  builder: (ctx, bans, _) {
                    if (bans.isEmpty) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 28),
                        child: Text(
                          tr('Lista vazia — todos os artistas são permitidos na Minha Onda'),
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: flow
                                ? ink2
                                : Theme.of(ctx).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      );
                    }
                    return ListView.separated(
                      shrinkWrap: true,
                      itemCount: bans.length,
                      separatorBuilder: (_, _) => flow
                          ? Divider(
                              height: 1,
                              thickness: 1,
                              color: ink.withValues(alpha: 0.09),
                            )
                          : const SizedBox(height: 4),
                      itemBuilder: (ctx, i) {
                        final b = bans[i];
                        return ListTile(
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                          leading: flow
                              ? PolyMinimalIcon(
                                  PolyIconKind.ban,
                                  size: 17,
                                  color: ink2,
                                )
                              : const Icon(Icons.person_off_rounded, size: 20),
                          title: Text(
                            b.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: flow ? ink : null,
                            ),
                          ),
                          trailing: TextButton(
                            onPressed: () =>
                                unbanWaveArtist(b.ak),
                            child: Text(
                              tr('Restaurar'),
                              style: flow ? TextStyle(color: ink) : null,
                            ),
                          ),
                        );
                      },
                    );
                  },
                ),
              ),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => Navigator.of(dc).pop(),
                  child: Text(
                    tr('Fechar'),
                    style: flow ? TextStyle(color: ink2) : null,
                  ),
                ),
              ),
            ],
          ),
        );
        if (flow) {
          final screen = MediaQuery.sizeOf(dc);
          return Dialog(
            backgroundColor: bg,
            surfaceTintColor: Colors.transparent,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
              side: BorderSide(color: hairline),
            ),
            clipBehavior: Clip.antiAlias,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: math.min(440.0, math.max(280.0, screen.width - 48.0)),
                maxHeight:
                    math.min(460.0, math.max(220.0, screen.height - 40.0)),
              ),
              child: inner,
            ),
          );
        }
        return _DesktopDialogFrame(
          maxWidth: 440,
          maxHeight: 460,
          child: inner,
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final listenable = Listenable.merge([
      waveMood,
      waveCharacter,
      waveDurationFilter,
      waveShowStreak,
      waveListenedCount,
      waveStreak,
      waveBans,
    ]);

    if (isFlowSurfacePreset()) {
      return AnimatedBuilder(
        animation: listenable,
        builder: (context, _) => _buildFlowWaveDialog(context),
      );
    }

    final cs = Theme.of(context).colorScheme;
    return _DesktopDialogFrame(
      maxWidth: 680,
      maxHeight: 720,
      child: AnimatedBuilder(
        animation: listenable,
        builder: (context, _) {
          final moodCur = waveMood.value;
          final charCur = waveCharacter.value;
          final durOn = waveDurationFilter.value;
          final streakOn = waveShowStreak.value;
          final st = waveStreak.value;
          final listened = waveListenedCount.value;
          final unlocked = listened >= 30;
          final bans = waveBans.value;
          final hasCustom = moodCur != 0 || charCur != 0;
          final streakPart =
              (streakOn && st.streak > 0) ? ' · ${tr('sequência')} ${st.streak}' : '';
          final summaryLine =
              '${tr(waveMoodLabel(moodCur))} · ${tr(waveCharLabel(charCur))}$streakPart';

          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 18, 16, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        tr('Minha Onda'),
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.2,
                            ),
                      ),
                    ),
                    IconButton(
                      tooltip: tr('Fechar'),
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close_rounded, size: 20),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 22),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildTopBanner(context, cs, summaryLine, hasCustom),
                      const SizedBox(height: 18),
                      _sectionLabel(cs, tr('Humor')),
                      const SizedBox(height: 8),
                      _buildMoodGrid(cs, moodCur),
                      const SizedBox(height: 18),
                      _sectionLabel(cs, tr('Estilo do fluxo')),
                      const SizedBox(height: 8),
                      _buildCharGrid(cs, charCur, unlocked, listened),
                      if (!unlocked) ...[
                        const SizedBox(height: 10),
                        _buildUnlockHint(context, cs, listened),
                      ],
                      const SizedBox(height: 18),
                      _sectionLabel(cs, tr('Parâmetros da onda')),
                      const SizedBox(height: 8),
                      _buildWaveParamsPanel(context, cs, streakOn, durOn, bans),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildFlowWaveDialog(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark ? const Color(0xFF000000) : const Color(0xFFF4F3EE);
    final pillBg = isDark ? const Color(0xFF111318) : const Color(0xFFECEAE3);
    final ink = isDark ? const Color(0xFFFFFFFF) : const Color(0xFF141416);
    final ink2 = isDark ? const Color(0xFF8E95A3) : const Color(0xFF6B6B73);
    final ink3 = ink.withValues(alpha: isDark ? 0.42 : 0.44);
    final hairline = ink.withValues(alpha: isDark ? 0.11 : 0.10);
    final hairlineSub = ink.withValues(alpha: 0.09);
    final ctaBg = isDark ? const Color(0xFFFFFFFF) : const Color(0xFF141416);
    final ctaFg = isDark ? const Color(0xFF000000) : const Color(0xFFFFFFFF);

    final moodCur = waveMood.value;
    final charCur = waveCharacter.value;
    final durOn = waveDurationFilter.value;
    final streakOn = waveShowStreak.value;
    final st = waveStreak.value;
    final listened = waveListenedCount.value;
    final unlocked = listened >= 30;
    final bans = waveBans.value;
    final hasCustom = moodCur != 0 || charCur != 0;
    final streakPart =
        (streakOn && st.streak > 0) ? ' · ${tr('sequência')} ${st.streak}' : '';
    final summaryLine =
        '${tr(waveMoodLabel(moodCur))} · ${tr(waveCharLabel(charCur))}$streakPart';
    final banSub = bans.isEmpty
        ? tr('Artistas que a onda pula')
        : tr('Artistas ocultos: {n}').replaceAll('{n}', '${bans.length}');

    const moodDots = <Color>[
      Color(0xFF8E8E98),
      Color(0xFF60A5FA),
      Color(0xFFFF9F2E),
      Color(0xFF34D399),
      Color(0xFFA78BFA),
    ];

    Widget kicker(String left, [String? right]) => Padding(
          padding: const EdgeInsets.only(top: 18, bottom: 9),
          child: Row(
            children: [
              Text(
                left.toUpperCase(),
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.2,
                  color: ink3,
                ),
              ),
              const Spacer(),
              if (right != null)
                Text(
                  right.toUpperCase(),
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 1.1,
                    color: ink3,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
            ],
          ),
        );

    final screen = MediaQuery.sizeOf(context);
    final maxW = math.min(640.0, math.max(280.0, screen.width - 48.0));
    final maxH = math.min(680.0, math.max(260.0, screen.height - 40.0));

    return Dialog(
      backgroundColor: bg,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: hairline),
      ),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxW, maxHeight: maxH),
        child: ColoredBox(
          color: bg,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Header
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 18, 16, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            tr('Minha Onda'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 19,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.3,
                              height: 1.15,
                              color: ink,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            summaryLine,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12.2, color: ink2),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    Tooltip(
                      message: tr('Fechar'),
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => Navigator.of(context).pop(),
                          child: Container(
                            width: 32,
                            height: 32,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(color: hairline),
                            ),
                            alignment: Alignment.center,
                            child: Icon(
                              Icons.close_rounded,
                              size: 17,
                              color: ink2,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, thickness: 1, color: hairlineSub),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(22, 16, 22, 22),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Monochrome top bar
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          color: bg,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: hairline),
                        ),
                        child: Row(
                          children: [
                            PolyMinimalIcon(
                              PolyIconKind.wave,
                              size: 20,
                              color: ink,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    tr('Fluxo personalizado'),
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w700,
                                      color: ink,
                                    ),
                                  ),
                                  const SizedBox(height: 1),
                                  Text(
                                    summaryLine,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11.8,
                                      color: ink2,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (hasCustom) ...[
                              const SizedBox(width: 8),
                              MouseRegion(
                                cursor: SystemMouseCursors.click,
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: _resetFilters,
                                  child: Container(
                                    height: 34,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                    ),
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(color: hairline),
                                    ),
                                    alignment: Alignment.center,
                                    child: Text(
                                      tr('Redefinir'),
                                      style: TextStyle(
                                        fontSize: 12.2,
                                        fontWeight: FontWeight.w600,
                                        color: ink2,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                            const SizedBox(width: 8),
                            MouseRegion(
                              cursor: _startingWave
                                  ? SystemMouseCursors.basic
                                  : SystemMouseCursors.click,
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap:
                                    _startingWave ? null : _startWaveAndClose,
                                child: Container(
                                  height: 34,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                  ),
                                  decoration: BoxDecoration(
                                    color: ctaBg,
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  alignment: Alignment.center,
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (_startingWave)
                                        SizedBox.square(
                                          dimension: 14,
                                          child: PolyLiquidLoader(
                                            strokeWidth: 1.8,
                                            color: ctaFg,
                                          ),
                                        )
                                      else
                                        Icon(
                                          Icons.play_arrow_rounded,
                                          size: 17,
                                          color: ctaFg,
                                        ),
                                      const SizedBox(width: 5),
                                      Text(
                                        tr('Ligar'),
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w700,
                                          color: ctaFg,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      kicker(tr('Humor'), '${_desktopWaveMoods.length}'),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (var i = 0; i < _desktopWaveMoods.length; i++)
                            MouseRegion(
                              cursor: SystemMouseCursors.click,
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () {
                                  tick();
                                  setWaveMood(_desktopWaveMoods[i].$1);
                                },
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 150),
                                  curve: Curves.easeOutCubic,
                                  height: 36,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                  ),
                                  decoration: BoxDecoration(
                                    color: moodCur == _desktopWaveMoods[i].$1
                                        ? ctaBg
                                        : bg,
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                      color: moodCur == _desktopWaveMoods[i].$1
                                          ? ctaBg
                                          : hairline,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Container(
                                        width: 6.5,
                                        height: 6.5,
                                        decoration: BoxDecoration(
                                          color: moodDots[i % moodDots.length],
                                          shape: BoxShape.circle,
                                        ),
                                      ),
                                      const SizedBox(width: 7),
                                      Text(
                                        tr(_desktopWaveMoods[i].$2),
                                        style: TextStyle(
                                          fontSize: 12.8,
                                          fontWeight:
                                              moodCur == _desktopWaveMoods[i].$1
                                                  ? FontWeight.w700
                                                  : FontWeight.w600,
                                          color:
                                              moodCur == _desktopWaveMoods[i].$1
                                                  ? ctaFg
                                                  : ink,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                      kicker(
                        tr('Estilo do fluxo'),
                        unlocked ? '30/30' : '${listened.clamp(0, 30)}/30',
                      ),
                      LayoutBuilder(
                        builder: (context, constraints) {
                          const gap = 8.0;
                          final itemW = (constraints.maxWidth - gap) / 2;
                          return Wrap(
                            spacing: gap,
                            runSpacing: gap,
                            children: [
                              for (final item in _desktopWaveChars)
                                Builder(
                                  builder: (context) {
                                    final locked = !unlocked && item.$1 != 0;
                                    final selected =
                                        !locked && charCur == item.$1;
                                    return SizedBox(
                                      width: itemW,
                                      child: MouseRegion(
                                        cursor: locked
                                            ? SystemMouseCursors.forbidden
                                            : SystemMouseCursors.click,
                                        child: GestureDetector(
                                          behavior: HitTestBehavior.opaque,
                                          onTap: locked
                                              ? null
                                              : () {
                                                  tick();
                                                  setWaveCharacter(item.$1);
                                                },
                                          child: AnimatedContainer(
                                            duration: const Duration(
                                              milliseconds: 150,
                                            ),
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 13,
                                              vertical: 11,
                                            ),
                                            decoration: BoxDecoration(
                                              color: selected ? ctaBg : bg,
                                              borderRadius:
                                                  BorderRadius.circular(12),
                                              border: Border.all(
                                                color: selected
                                                    ? ctaBg
                                                    : (locked
                                                        ? hairlineSub
                                                        : hairline),
                                              ),
                                            ),
                                            child: Row(
                                              children: [
                                                Expanded(
                                                  child: Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .start,
                                                    mainAxisSize:
                                                        MainAxisSize.min,
                                                    children: [
                                                      Text(
                                                        tr(item.$2),
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: TextStyle(
                                                          fontSize: 13,
                                                          fontWeight: selected
                                                              ? FontWeight.w700
                                                              : FontWeight.w600,
                                                          color: locked
                                                              ? ink3
                                                              : (selected
                                                                  ? ctaFg
                                                                  : ink),
                                                        ),
                                                      ),
                                                      const SizedBox(height: 2),
                                                      Text(
                                                        locked
                                                            ? tr('{n} de 30 faixas')
                                                                .replaceAll(
                                                                  '{n}',
                                                                  '${listened.clamp(0, 30)}',
                                                                )
                                                            : tr(item.$4),
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: TextStyle(
                                                          fontSize: 11,
                                                          color: locked
                                                              ? ink3
                                                              : (selected
                                                                  ? ctaFg
                                                                      .withValues(
                                                                      alpha:
                                                                          0.72,
                                                                    )
                                                                  : ink2),
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                                const SizedBox(width: 8),
                                                if (locked)
                                                  Icon(
                                                    Icons.lock_outline_rounded,
                                                    size: 15,
                                                    color: ink3,
                                                  )
                                                else if (selected)
                                                  Container(
                                                    width: 18,
                                                    height: 18,
                                                    decoration: BoxDecoration(
                                                      color: ctaFg,
                                                      shape: BoxShape.circle,
                                                    ),
                                                    alignment: Alignment.center,
                                                    child: PolyMinimalIcon(
                                                      PolyIconKind.check,
                                                      size: 11,
                                                      color: ctaBg,
                                                      strokeWidth: 2.0,
                                                    ),
                                                  )
                                                else
                                                  Container(
                                                    width: 18,
                                                    height: 18,
                                                    decoration: BoxDecoration(
                                                      shape: BoxShape.circle,
                                                      border: Border.all(
                                                        color: hairline,
                                                        width: 1.2,
                                                      ),
                                                    ),
                                                  ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                            ],
                          );
                        },
                      ),
                      if (!unlocked)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            tr('Libera após 30 faixas ({n}/30)')
                                .replaceAll('{n}', '${listened.clamp(0, 30)}'),
                            style: TextStyle(fontSize: 11.5, color: ink3),
                          ),
                        ),
                      kicker(tr('Parâmetros da onda')),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: bg,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: hairline),
                        ),
                        child: Material(
                          type: MaterialType.transparency,
                          borderRadius: BorderRadius.circular(14),
                          clipBehavior: Clip.antiAlias,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 12,
                                ),
                                child: Row(
                                  children: [
                                    PolyMinimalIcon(
                                      PolyIconKind.flame,
                                      size: 17,
                                      color: ink2,
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            tr('Chama de faixas seguidas'),
                                            style: TextStyle(
                                              fontSize: 13.5,
                                              fontWeight: FontWeight.w600,
                                              color: ink,
                                            ),
                                          ),
                                          const SizedBox(height: 1),
                                          Text(
                                            tr('Mostrar na Minha Onda o contador de faixas ouvidas sem pular'),
                                            style: TextStyle(
                                              fontSize: 11.5,
                                              color: ink2,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    PolySettingsSwitch(
                                      value: streakOn,
                                      onChanged: (nv) {
                                        tick();
                                        setWaveShowStreak(nv);
                                      },
                                    ),
                                  ],
                                ),
                              ),
                              Divider(
                                height: 1,
                                thickness: 1,
                                color: hairlineSub,
                              ),
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 12,
                                ),
                                child: Row(
                                  children: [
                                    PolyMinimalIcon(
                                      PolyIconKind.clock,
                                      size: 17,
                                      color: ink2,
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            tr('Filtro de duração'),
                                            style: TextStyle(
                                              fontSize: 13.5,
                                              fontWeight: FontWeight.w600,
                                              color: ink,
                                            ),
                                          ),
                                          const SizedBox(height: 1),
                                          Text(
                                            tr('Excluir trechos curtos e mixes longos'),
                                            style: TextStyle(
                                              fontSize: 11.5,
                                              color: ink2,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    PolySettingsSwitch(
                                      value: durOn,
                                      onChanged: (nv) {
                                        tick();
                                        setWaveDurationFilter(nv);
                                      },
                                    ),
                                  ],
                                ),
                              ),
                              Divider(
                                height: 1,
                                thickness: 1,
                                color: hairlineSub,
                              ),
                              InkWell(
                                onTap: _openTastePicker,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 12,
                                  ),
                                  child: Row(
                                    children: [
                                      PolyMinimalIcon(
                                        PolyIconKind.heart,
                                        size: 17,
                                        color: ink2,
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              tr('Artistas favoritos'),
                                              style: TextStyle(
                                                fontSize: 13.5,
                                                fontWeight: FontWeight.w600,
                                                color: ink,
                                              ),
                                            ),
                                            const SizedBox(height: 1),
                                            Text(
                                              tr('Escolha artistas — a onda se adapta a eles'),
                                              style: TextStyle(
                                                fontSize: 11.5,
                                                color: ink2,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      if (_followedArtists.isNotEmpty) ...[
                                        const SizedBox(width: 10),
                                        WaveFollowedArtistsPreview(
                                          artists: [
                                            for (final a in _followedArtists)
                                              (name: a.name, avatar: a.avatar),
                                          ],
                                          cutoutColor: bg,
                                        ),
                                      ],
                                      const SizedBox(width: 6),
                                      PolyMinimalIcon(
                                        PolyIconKind.chevronRight,
                                        size: 16,
                                        color: ink3,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              Divider(
                                height: 1,
                                thickness: 1,
                                color: hairlineSub,
                              ),
                              InkWell(
                                onTap: _shaking ? null : _shakeWave,
                                child: Opacity(
                                  opacity: _shaking ? 0.55 : 1.0,
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                      vertical: 12,
                                    ),
                                    child: Row(
                                      children: [
                                        PolyMinimalIcon(
                                          PolyIconKind.shuffle,
                                          size: 17,
                                          color: ink2,
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                tr('Agitar a onda'),
                                                style: TextStyle(
                                                  fontSize: 13.5,
                                                  fontWeight: FontWeight.w600,
                                                  color: ink,
                                                ),
                                              ),
                                              const SizedBox(height: 1),
                                              Text(
                                                tr('Mudar a direção atual e descobrir novos artistas'),
                                                style: TextStyle(
                                                  fontSize: 11.5,
                                                  color: ink2,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(width: 10),
                                        if (_shaking)
                                          SizedBox.square(
                                            dimension: 15,
                                            child: PolyLiquidLoader(
                                              strokeWidth: 1.8,
                                              color: ink2,
                                            ),
                                          )
                                        else
                                          PolyMinimalIcon(
                                            PolyIconKind.chevronRight,
                                            size: 16,
                                            color: ink3,
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              Divider(
                                height: 1,
                                thickness: 1,
                                color: hairlineSub,
                              ),
                              InkWell(
                                onTap: _openBansDialog,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 12,
                                  ),
                                  child: Row(
                                    children: [
                                      PolyMinimalIcon(
                                        PolyIconKind.ban,
                                        size: 17,
                                        color: ink2,
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              tr('Artistas ocultos'),
                                              style: TextStyle(
                                                fontSize: 13.5,
                                                fontWeight: FontWeight.w600,
                                                color: ink,
                                              ),
                                            ),
                                            const SizedBox(height: 1),
                                            Text(
                                              banSub,
                                              style: TextStyle(
                                                fontSize: 11.5,
                                                color: ink2,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      if (bans.isNotEmpty) ...[
                                        const SizedBox(width: 8),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 7,
                                            vertical: 2,
                                          ),
                                          decoration: BoxDecoration(
                                            color: pillBg,
                                            borderRadius:
                                                BorderRadius.circular(999),
                                            border: Border.all(color: hairline),
                                          ),
                                          child: Text(
                                            '${bans.length}',
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w700,
                                              color: ink,
                                              fontFeatures: const [
                                                FontFeature.tabularFigures(),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ],
                                      const SizedBox(width: 6),
                                      PolyMinimalIcon(
                                        PolyIconKind.chevronRight,
                                        size: 16,
                                        color: ink3,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sectionLabel(ColorScheme cs, String text) => Padding(
        padding: const EdgeInsets.only(left: 4),
        child: Text(
          text.toUpperCase(),
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.9,
            color: cs.primary,
          ),
        ),
      );

  Widget _buildTopBanner(
    BuildContext context,
    ColorScheme cs,
    String summaryLine,
    bool hasCustom,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: DesktopTokens.cardSurface(context, glass: false),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: cs.onSurface.withValues(alpha: 0.08)),
      ),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: cs.primaryContainer,
              borderRadius: BorderRadius.circular(14),
            ),
            alignment: Alignment.center,
            child: Icon(
              Icons.waves_rounded,
              size: 24,
              color: cs.onPrimaryContainer,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tr('Fluxo personalizado'),
                  style: const TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  summaryLine,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
                ),
              ],
            ),
          ),
          if (hasCustom) ...[
            IconButton.filledTonal(
              tooltip: tr('Redefinir filtros da onda'),
              onPressed: _resetFilters,
              icon: const Icon(Icons.restart_alt_rounded, size: 20),
            ),
            const SizedBox(width: 8),
          ],
          IconButton.filled(
            tooltip: tr('Iniciar Minha Onda'),
            onPressed: _startingWave ? null : _startWaveAndClose,
            icon: _startingWave
                ? SizedBox.square(
                    dimension: 18,
                    child: PolyLiquidLoader(
                      strokeWidth: 2,
                      color: cs.onPrimary,
                    ),
                  )
                : const Icon(Icons.play_arrow_rounded, size: 24),
          ),
        ],
      ),
    );
  }

  Widget _buildMoodGrid(ColorScheme cs, int moodCur) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final cols = w >= 540 ? 3 : 2;
        const gap = 10.0;
        final itemW = (w - gap * (cols - 1)) / cols;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final item in _desktopWaveMoods)
              SizedBox(
                width: itemW,
                child: _WaveChoiceCard(
                  title: tr(item.$2),
                  subtitle: tr(item.$4),
                  icon: item.$3,
                  accent: item.$1 == 0 ? cs.primary : item.$5,
                  selected: moodCur == item.$1,
                  locked: false,
                  onTap: () {
                    tick();
                    setWaveMood(item.$1);
                  },
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _buildCharGrid(
    ColorScheme cs,
    int charCur,
    bool unlocked,
    int listened,
  ) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        const cols = 2;
        const gap = 10.0;
        final itemW = (w - gap * (cols - 1)) / cols;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final item in _desktopWaveChars)
              Builder(
                builder: (context) {
                  final locked = !unlocked && item.$1 != 0;
                  final sub = locked
                      ? tr('{n} de 30 faixas')
                          .replaceAll('{n}', '${listened.clamp(0, 30)}')
                      : tr(item.$4);
                  return SizedBox(
                    width: itemW,
                    child: _WaveChoiceCard(
                      title: tr(item.$2),
                      subtitle: sub,
                      icon: locked ? Icons.lock_rounded : item.$3,
                      accent: item.$1 == 0 ? cs.primary : item.$5,
                      selected: !locked && charCur == item.$1,
                      locked: locked,
                      onTap: locked
                          ? null
                          : () {
                              tick();
                              setWaveCharacter(item.$1);
                            },
                    ),
                  );
                },
              ),
          ],
        );
      },
    );
  }

  Widget _buildUnlockHint(BuildContext context, ColorScheme cs, int listened) {
    final rem = math.max(1, 30 - listened);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: DesktopTokens.cardSurface(context, glass: false),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: cs.onSurface.withValues(alpha: 0.08)),
      ),
      child: Row(
        children: [
          Icon(Icons.model_training_rounded, size: 18, color: cs.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              tr('Ouça mais {n} faixas para liberar a escolha do estilo do fluxo')
                  .replaceAll('{n}', '$rem'),
              style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '${listened.clamp(0, 30)}/30',
            style: TextStyle(
              fontWeight: FontWeight.w800,
              color: cs.onSurface,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWaveParamsPanel(
    BuildContext context,
    ColorScheme cs,
    bool streakOn,
    bool durOn,
    List<WaveBanEntry> bans,
  ) {
    final banSub = bans.isEmpty
        ? tr('Artistas que a onda pula')
        : tr('Artistas ocultos: {n}').replaceAll('{n}', '${bans.length}');
    return Container(
      decoration: BoxDecoration(
        color: DesktopTokens.cardSurface(context, glass: false),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: cs.onSurface.withValues(alpha: 0.08)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SwitchListTile(
            tileColor: Colors.transparent,
            secondary: Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: cs.secondaryContainer.withValues(alpha: 0.65),
                borderRadius: BorderRadius.circular(12),
              ),
              alignment: Alignment.center,
              child: const StreakFireIcon(size: 20),
            ),
            title: Text(
              tr('Chama de faixas seguidas'),
              style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
            ),
            subtitle: Text(
              tr('Mostrar na Minha Onda o contador de faixas ouvidas sem pular'),
              style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
            ),
            value: streakOn,
            onChanged: (nv) {
              tick();
              setWaveShowStreak(nv);
            },
          ),
          Divider(
            height: 1,
            thickness: 1,
            indent: 70,
            endIndent: 18,
            color: cs.onSurface.withValues(alpha: 0.08),
          ),
          SwitchListTile(
            tileColor: Colors.transparent,
            secondary: _dialogIconBadge(cs, Icons.timelapse_rounded),
            title: Text(
              tr('Filtro de duração'),
              style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
            ),
            subtitle: Text(
              tr('Excluir trechos curtos e mixes longos'),
              style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
            ),
            value: durOn,
            onChanged: (nv) {
              tick();
              setWaveDurationFilter(nv);
            },
          ),
          Divider(
            height: 1,
            thickness: 1,
            indent: 70,
            endIndent: 18,
            color: cs.onSurface.withValues(alpha: 0.08),
          ),
          ListTile(
            tileColor: Colors.transparent,
            leading: _dialogIconBadge(cs, Icons.favorite_outline_rounded),
            title: Text(
              tr('Artistas favoritos'),
              style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
            ),
            subtitle: Text(
              tr('Escolha artistas — a onda se adapta a eles'),
              style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
            ),
            trailing: Icon(Icons.chevron_right_rounded, color: cs.onSurfaceVariant),
            onTap: _openTastePicker,
          ),
          Divider(
            height: 1,
            thickness: 1,
            indent: 70,
            endIndent: 18,
            color: cs.onSurface.withValues(alpha: 0.08),
          ),
          ListTile(
            tileColor: Colors.transparent,
            leading: _dialogIconBadge(cs, Icons.shuffle_rounded),
            title: Text(
              tr('Agitar a onda'),
              style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
            ),
            subtitle: Text(
              tr('Mudar a direção atual e descobrir novos artistas'),
              style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
            ),
            trailing: _shaking
                ? SizedBox.square(
                    dimension: 16,
                    child: PolyLiquidLoader(
                      strokeWidth: 1.8,
                      color: cs.onSurfaceVariant,
                    ),
                  )
                : Icon(Icons.chevron_right_rounded, color: cs.onSurfaceVariant),
            onTap: _shaking ? null : _shakeWave,
          ),
          Divider(
            height: 1,
            thickness: 1,
            indent: 70,
            endIndent: 18,
            color: cs.onSurface.withValues(alpha: 0.08),
          ),
          ListTile(
            tileColor: Colors.transparent,
            leading: _dialogIconBadge(cs, Icons.person_off_rounded),
            title: Text(
              tr('Artistas ocultos'),
              style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
            ),
            subtitle: Text(
              banSub,
              style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (bans.isNotEmpty) ...[
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                    decoration: BoxDecoration(
                      color: DesktopTokens.elevatedSurface(context, glass: false),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '${bans.length}',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                Icon(Icons.chevron_right_rounded, color: cs.onSurfaceVariant),
              ],
            ),
            onTap: _openBansDialog,
          ),
        ],
      ),
    );
  }
}

class _WaveChoiceCard extends StatelessWidget {
  const _WaveChoiceCard({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.accent,
    required this.selected,
    required this.locked,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final Color accent;
  final bool selected;
  final bool locked;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final bg = selected
        ? cs.primaryContainer
        : DesktopTokens.solidSurfaceLow(context);
    final fg = selected ? cs.onPrimaryContainer : cs.onSurface;
    final subFg = selected
        ? cs.onPrimaryContainer.withValues(alpha: 0.84)
        : cs.onSurfaceVariant;
    final iconBg = selected
        ? accent.withValues(alpha: 0.24)
        : accent.withValues(alpha: 0.14);

    return Opacity(
      opacity: locked ? 0.50 : 1.0,
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(20),
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: selected
                    ? cs.primary
                    : cs.onSurface.withValues(alpha: 0.09),
                width: selected ? 1.5 : 1.0,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: iconBg,
                        borderRadius: BorderRadius.circular(11),
                      ),
                      alignment: Alignment.center,
                      child: Icon(
                        icon,
                        size: 20,
                        color: selected ? cs.primary : accent,
                      ),
                    ),
                    const Spacer(),
                    AnimatedOpacity(
                      opacity: selected ? 1.0 : 0.0,
                      duration: const Duration(milliseconds: 140),
                      child: Container(
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(
                          color: cs.primary,
                          shape: BoxShape.circle,
                        ),
                        alignment: Alignment.center,
                        child: Icon(
                          Icons.check_rounded,
                          size: 14,
                          color: cs.onPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: fg,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.3,
                    color: subFg,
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

// ───────────────────────── Equalizer Dialog (D.eq) ─────────────────────────

/// Centered Material 3 Desktop dialog for the equalizer (`D.eq`), supporting
/// universal and per-track individual presets with live response curve.
/// Opens immediately even before playback starts (never deadlocks on idle deck).
Future<void> showDesktopEqualizerDialog(BuildContext context) async {
  PolyAudioHandler? handler;
  AndroidEqualizer? eq;
  AndroidEqualizerParameters? params;
  try {
    handler = _safeAudio();
    if (handler != null) {
      eq = handler.equalizer;
      params = await handler.peekEqualizerParameters();
    }
  } catch (_) {
    params = null;
  }
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (ctx) {
      final isDark = Theme.of(ctx).brightness == Brightness.dark;
      final bg = isDark ? const Color(0xFF000000) : const Color(0xFFF4F3EE);
      final borderCol = isDark
          ? Colors.white.withValues(alpha: 0.10)
          : Colors.black.withValues(alpha: 0.10);
      return Dialog(
        backgroundColor: bg,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: borderCol, width: 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520, maxHeight: 680),
          child: PolyEqualizerPanel(
            handler: handler,
            eq: eq,
            params: params,
            onClose: () => Navigator.of(ctx).pop(),
          ),
        ),
      );
    },
  );
}

// ───────────────────────── Sleep Timer Dialog (D.sleep) ─────────────────────────

/// Centered Material 3 Desktop dialog for the sleep timer (`D.sleep`).
Future<void> showDesktopSleepDialog(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (_) => const _DesktopSleepDialog(),
  );
}

class _DesktopSleepDialog extends StatefulWidget {
  const _DesktopSleepDialog();

  @override
  State<_DesktopSleepDialog> createState() => _DesktopSleepDialogState();
}

class _DesktopSleepDialogState extends State<_DesktopSleepDialog> {
  final TextEditingController _customCtrl = TextEditingController();
  late int _tab;
  String? _customError;

  @override
  void initState() {
    super.initState();
    final after = _safeAudio()?.sleepAfterTracks;
    _tab = (after != null && after > 1) ? 1 : 0;
  }

  @override
  void dispose() {
    _customCtrl.dispose();
    super.dispose();
  }

  void _pickMinutes(int minutes, String label) {
    tick();
    final handler = _safeAudio();
    handler?.setSleepAfterTracks(null);
    handler?.setSleepTimer(Duration(minutes: minutes));
    final messenger = ScaffoldMessenger.maybeOf(context);
    Navigator.of(context).pop();
    messenger?.showSnackBar(
      SnackBar(content: Text('${tr('Timer de sono')}: $label')),
    );
  }

  void _pickTracks(int count, String label) {
    tick();
    final handler = _safeAudio();
    handler?.setSleepTimer(null);
    handler?.setSleepAfterTracks(count);
    final messenger = ScaffoldMessenger.maybeOf(context);
    Navigator.of(context).pop();
    messenger?.showSnackBar(
      SnackBar(content: Text('${tr('Timer de sono')}: $label')),
    );
  }

  void _submitCustomMinutes() {
    final parsed = int.tryParse(_customCtrl.text.trim());
    if (parsed == null || parsed < 1 || parsed > 720) {
      setState(() => _customError = tr('Informe um tempo de 1 a 720 minutos'));
      return;
    }
    _pickMinutes(parsed, '$parsed ${tr('min')}');
  }

  void _resetTimer() {
    tick();
    final handler = _safeAudio();
    handler?.setSleepTimer(null);
    handler?.setSleepAfterTracks(null);
    setState(() => _customError = null);
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(tr('Timer de sono cancelado'))),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final handler = _safeAudio();
    final at = handler?.sleepAt;
    final afterTracks = handler?.sleepAfterTracks;
    final left = at?.difference(DateTime.now());
    final active = at != null || afterTracks != null;
    final leftMin = left != null ? (left.inMinutes + 1).clamp(1, 999) : 0;

    String? activeSub;
    if (afterTracks != null) {
      activeSub = afterTracks == 1
          ? tr('Ativo: até o fim da faixa')
          : tr('Ativo: em {n} faixa(s)').replaceAll('{n}', '$afterTracks');
    } else if (left != null) {
      activeSub = tr('Ativo: em {n} min').replaceAll('{n}', '$leftMin');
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

    return _DesktopDialogFrame(
      maxWidth: 480,
      maxHeight: 640,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 20, 24, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                _dialogIconBadge(cs, Icons.bedtime_rounded),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        tr('Timer de sono'),
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.w800,
                            ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        activeSub ?? tr('A música para suavemente sozinha'),
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight:
                              active ? FontWeight.w600 : FontWeight.w400,
                          color: active ? cs.primary : cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (active) ...[
                  const SizedBox(width: 8),
                  FilledButton.tonal(
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      shape: const StadiumBorder(),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                    ),
                    onPressed: _resetTimer,
                    child: Text(tr('Redefinir')),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 16),
            Container(
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(
                    color: cs.onSurface.withValues(alpha: 0.10),
                    width: 1,
                  ),
                ),
              ),
              child: Row(
                children: [
                  _segOption(
                    cs,
                    icon: Icons.schedule_rounded,
                    label: tr('Por tempo'),
                    selected: _tab == 0,
                    onTap: () {
                      tick();
                      setState(() => _tab = 0);
                    },
                  ),
                  _segOption(
                    cs,
                    icon: Icons.music_note_rounded,
                    label: tr('Por faixas'),
                    selected: _tab == 1,
                    onTap: () {
                      tick();
                      setState(() => _tab = 1);
                    },
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      decoration: BoxDecoration(
                        color: DesktopTokens.cardSurface(context, glass: false),
                        borderRadius: BorderRadius.circular(22),
                        border: Border.all(
                          color: cs.onSurface.withValues(alpha: 0.08),
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: _tab == 0
                            ? [
                                for (var i = 0; i < timeRows.length; i++) ...[
                                  if (i > 0) _rowDivider(cs),
                                  _SleepOptionRow(
                                    icon: Icons.schedule_rounded,
                                    label: timeRows[i].$2,
                                    selected: at != null &&
                                        (leftMin - timeRows[i].$1).abs() <= 1,
                                    onTap: () => _pickMinutes(
                                      timeRows[i].$1,
                                      timeRows[i].$2,
                                    ),
                                  ),
                                ],
                                _rowDivider(cs),
                                _SleepOptionRow(
                                  icon: Icons.music_note_rounded,
                                  label: tr('Até o fim da faixa atual'),
                                  selected: afterTracks == 1,
                                  onTap: () => _pickTracks(
                                    1,
                                    tr('Após a faixa atual'),
                                  ),
                                ),
                              ]
                            : [
                                for (var i = 0; i < trackRows.length; i++) ...[
                                  if (i > 0) _rowDivider(cs),
                                  _SleepOptionRow(
                                    icon: Icons.music_note_rounded,
                                    label: trackRows[i].$2,
                                    selected: afterTracks == trackRows[i].$1,
                                    onTap: () => _pickTracks(
                                      trackRows[i].$1,
                                      trackRows[i].$2,
                                    ),
                                  ),
                                ],
                              ],
                      ),
                    ),
                    if (_tab == 0) ...[
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _customCtrl,
                              keyboardType: TextInputType.number,
                              inputFormatters: [
                                FilteringTextInputFormatter.digitsOnly,
                              ],
                              onChanged: (_) {
                                if (_customError != null) {
                                  setState(() => _customError = null);
                                }
                              },
                              onSubmitted: (_) => _submitCustomMinutes(),
                              decoration: InputDecoration(
                                isDense: true,
                                filled: true,
                                fillColor:
                                    DesktopTokens.solidSurfaceLow(context),
                                hintText: tr('Tempo personalizado em minutos…'),
                                errorText: _customError,
                                prefixIcon: Icon(
                                  Icons.timer_outlined,
                                  size: 19,
                                  color: cs.onSurfaceVariant,
                                ),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(16),
                                  borderSide: BorderSide(
                                    color: cs.onSurface.withValues(alpha: 0.10),
                                  ),
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(16),
                                  borderSide: BorderSide(
                                    color: cs.onSurface.withValues(alpha: 0.10),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          FilledButton.tonal(
                            onPressed: _submitCustomMinutes,
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(0, 44),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(16),
                              ),
                            ),
                            child: Text(tr('Definir')),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(tr('Fechar')),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _rowDivider(ColorScheme cs) => Divider(
        height: 1,
        thickness: 1,
        indent: 16,
        endIndent: 16,
        color: cs.onSurface.withValues(alpha: 0.08),
      );

  Widget _segOption(
    ColorScheme cs, {
    required IconData icon,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final fg = selected ? cs.onSurface : cs.onSurfaceVariant;
    final lineCol = isFlowSurfacePreset() ? cs.onSurface : cs.primary;
    return Expanded(
      child: InkWell(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(6)),
        onTap: onTap,
        child: Container(
          height: 40,
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: selected ? lineCol : Colors.transparent,
                width: 2,
              ),
            ),
          ),
          alignment: Alignment.center,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: fg),
              const SizedBox(width: 6),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SleepOptionRow extends StatelessWidget {
  const _SleepOptionRow({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: selected
          ? cs.primaryContainer.withValues(alpha: 0.55)
          : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          height: 50,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Icon(
                  icon,
                  size: 20,
                  color: selected ? cs.primary : cs.onSurfaceVariant,
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      color: selected ? cs.onPrimaryContainer : cs.onSurface,
                    ),
                  ),
                ),
                if (selected)
                  Icon(Icons.check_rounded, size: 18, color: cs.primary),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ───────────────────────── Add to Playlist Dialog (D.addpl) ─────────────────────────

/// Centered Material 3 Desktop dialog for adding [tracks] to a playlist (`D.addpl`).
Future<bool> showDesktopAddToPlaylistDialog(
  BuildContext context,
  List<Track> tracks,
) async {
  await TileOrder.instance.load().catchError((_) {});
  final list = await playlists().catchError((_) => <PlaylistInfo>[]);
  if (!context.mounted) return false;
  final added = await showDialog<bool>(
    context: context,
    builder: (_) => _DesktopAddToPlaylistDialog(
      initialPlaylists: list,
      tracks: tracks,
    ),
  );
  return added == true;
}

/// Adds [tracks] to a playlist of the account; says whether it worked, and what to tell.
Future<(bool, String)> addToSpotifyPlaylist(SpotifyItem p, List<Track> tracks) async {
  try {
    final ids = await spotifyTrackIds(tracks);
    if (ids.isEmpty) return (false, tr('O Spotify não tem esta música'));
    final added = await spotifyAddToPlaylist(playlist: p.id, ids: ids.toList());
    forgetSpotifyPlaylist(p.id);
    final text = added == 0
        ? tr('Já está em «{n}»')
        : added == 1
            ? tr('Adicionado a «{n}»')
            : tr('{k} → «{n}»').replaceAll('{k}', tracksWord(added));
    return (true, text.replaceAll('{n}', p.name));
  } catch (e) {
    debugPrint('spotify playlist: $e');
    return (false, tr('Não deu certo'));
  }
}

class _DesktopAddToPlaylistDialog extends StatefulWidget {
  const _DesktopAddToPlaylistDialog({
    required this.initialPlaylists,
    required this.tracks,
  });

  final List<PlaylistInfo> initialPlaylists;
  final List<Track> tracks;

  @override
  State<_DesktopAddToPlaylistDialog> createState() =>
      _DesktopAddToPlaylistDialogState();
}

class _DesktopAddToPlaylistDialogState
    extends State<_DesktopAddToPlaylistDialog> {
  final TextEditingController _searchCtrl = TextEditingController();
  final TextEditingController _newNameCtrl = TextEditingController();
  late final List<PlaylistInfo> _playlists =
      List<PlaylistInfo>.of(widget.initialPlaylists);
  String _query = '';
  bool _creatingNew = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    spotifyLibrary.addListener(_onSpotify);
  }

  void _onSpotify() => setState(() {});

  @override
  void dispose() {
    spotifyLibrary.removeListener(_onSpotify);
    _searchCtrl.dispose();
    _newNameCtrl.dispose();
    super.dispose();
  }

  Future<void> _addTo(PlaylistInfo p) async {
    if (_busy) return;
    tick();
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final nav = Navigator.of(context);
    try {
      if (widget.tracks.isNotEmpty) {
        await addTracksToPlaylist(id: p.id, tracks: widget.tracks);
        playlistsVersion.value++;
        unawaited(
          OfflineManager.instance.onTracksAddedToPlaylist(
            widget.tracks,
            playlistId: p.id,
            playlistName: p.name,
          ),
        );
      }
      if (mounted) {
        nav.pop(true);
        messenger?.showSnackBar(
          SnackBar(
            content: Text(
              widget.tracks.length <= 1
                  ? tr('Adicionado a «{n}»').replaceAll('{n}', p.name)
                  : tr('{k} → «{n}»')
                      .replaceAll('{k}', tracksWord(widget.tracks.length))
                      .replaceAll('{n}', p.name),
            ),
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        setState(() => _busy = false);
        messenger?.showSnackBar(
          SnackBar(content: Text(tr('Não deu certo'))),
        );
      }
    }
  }

  Future<void> _addToSpotify(SpotifyItem p) async {
    if (_busy) return;
    tick();
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final nav = Navigator.of(context);
    final (done, text) = await addToSpotifyPlaylist(p, widget.tracks);
    if (!mounted) return;
    if (done) {
      nav.pop(true);
    } else {
      setState(() => _busy = false);
    }
    messenger?.showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _createAndAdd() async {
    final clean = _newNameCtrl.text.trim();
    if (clean.isEmpty || _busy) return;
    tick();
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final nav = Navigator.of(context);
    try {
      final created = await createPlaylist(name: clean);
      if (widget.tracks.isNotEmpty) {
        await addTracksToPlaylist(id: created.id, tracks: widget.tracks);
        unawaited(
          OfflineManager.instance.onTracksAddedToPlaylist(
            widget.tracks,
            playlistId: created.id,
            playlistName: created.name,
          ),
        );
      }
      playlistsVersion.value++;
      if (mounted) {
        nav.pop(true);
        messenger?.showSnackBar(
          SnackBar(
            content: Text(
              tr('Adicionado a «{n}»').replaceAll('{n}', created.name),
            ),
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        setState(() => _busy = false);
        messenger?.showSnackBar(
          SnackBar(content: Text(tr('Não deu certo'))),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    if (_creatingNew) {
      return _DesktopDialogFrame(
        maxWidth: 440,
        maxHeight: 280,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 20, 24, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                tr('Nova playlist'),
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _newNameCtrl,
                autofocus: true,
                enabled: !_busy,
                maxLength: 80,
                onSubmitted: (_) => _createAndAdd(),
                decoration: InputDecoration(
                  hintText: tr('Título'),
                  counterText: '',
                  filled: true,
                  fillColor: DesktopTokens.solidSurfaceLow(context),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: BorderSide(
                      color: cs.onSurface.withValues(alpha: 0.10),
                    ),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: BorderSide(
                      color: cs.onSurface.withValues(alpha: 0.10),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 18),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () => setState(() => _creatingNew = false),
                    child: Text(tr('Cancelar')),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _busy ? null : _createAndAdd,
                    child: Text(tr('Criar')),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    final qLower = _query.trim().toLowerCase();
    final spotify = [
      if (spotifyActive.value)
        for (final p in spotifyLibrary.value ?? const <SpotifyItem>[])
          if (p.canEdit) p,
    ];
    final showSearch = _playlists.length + spotify.length >= 5;
    final shownSpotify = [
      for (final p in spotify)
        if (p.name.toLowerCase().contains(qLower)) p,
    ];
    final shown = qLower.isEmpty
        ? _playlists
        : [
            for (final p in _playlists)
              if (p.name.toLowerCase().contains(qLower)) p,
          ];

    return _DesktopDialogFrame(
      maxWidth: 480,
      maxHeight: 580,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(22, 18, 22, 16),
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
                        tr('Adicionar à playlist'),
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.w800,
                            ),
                      ),
                      if (widget.tracks.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          widget.tracks.length == 1
                              ? widget.tracks.first.title
                              : tracksWord(widget.tracks.length),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                IconButton(
                  tooltip: tr('Fechar'),
                  onPressed: () => Navigator.of(context).pop(false),
                  icon: const Icon(Icons.close_rounded, size: 20),
                ),
              ],
            ),
            if (showSearch) ...[
              const SizedBox(height: 12),
              SizedBox(
                height: 42,
                child: TextField(
                  controller: _searchCtrl,
                  onChanged: (v) => setState(() => _query = v),
                  style: const TextStyle(fontSize: 14),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: tr('Para playlist…'),
                    hintStyle: TextStyle(
                      fontSize: 14,
                      color: cs.onSurfaceVariant,
                    ),
                    filled: true,
                    fillColor: DesktopTokens.solidSurfaceLow(context),
                    prefixIcon: Icon(
                      Icons.search_rounded,
                      size: 19,
                      color: cs.onSurfaceVariant,
                    ),
                    suffixIcon: _query.isEmpty
                        ? null
                        : IconButton(
                            tooltip: tr('Limpar'),
                            iconSize: 18,
                            onPressed: () {
                              _searchCtrl.clear();
                              setState(() => _query = '');
                            },
                            icon: Icon(
                              Icons.close_rounded,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(999),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 10),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                children: [
                  ListTile(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                    tileColor: Colors.transparent,
                    leading: _dialogIconBadge(cs, Icons.add_rounded),
                    title: Text(
                      tr('Nova playlist'),
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    onTap: _busy
                        ? null
                        : () {
                            tick();
                            setState(() => _creatingNew = true);
                          },
                  ),
                  if (spotifyActive.value)
                    ListTile(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                      tileColor: Colors.transparent,
                      leading: _dialogIconBadge(cs, Icons.add_rounded),
                      title: Text(
                        tr('Nova playlist no Spotify'),
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      onTap: _busy
                          ? null
                          : () async {
                              tick();
                              final made = await createOnSpotify(context);
                              if (made != null && mounted) await _addToSpotify(made);
                            },
                    ),
                  if (shown.isEmpty && shownSpotify.isEmpty && qLower.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 20,
                      ),
                      child: Text(
                        tr('Nenhuma playlist encontrada para «{q}»')
                            .replaceAll('{q}', _query.trim()),
                        textAlign: TextAlign.center,
                        style: TextStyle(color: cs.onSurfaceVariant),
                      ),
                    )
                  else ...[
                    for (final p in shown)
                      ListTile(
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                        tileColor: Colors.transparent,
                        leading: _playlistThumb(cs, p),
                        title: Text(
                          p.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(
                          tracksWord(p.tracks.length),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                        onTap: _busy ? null : () => _addTo(p),
                      ),
                    if (shownSpotify.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
                        child: Text(
                          tr('Playlists do Spotify'),
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                    for (final p in shownSpotify)
                      ListTile(
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                        tileColor: Colors.transparent,
                        leading: _thumb(cs, p.artwork),
                        title: Text(
                          p.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        onTap: _busy ? null : () => _addToSpotify(p),
                      ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _playlistThumb(ColorScheme cs, PlaylistInfo p) => _thumb(
        cs,
        TileOrder.instance.playlistCover(p.id) ??
            (p.tracks.isNotEmpty ? p.tracks.first.artwork : null),
      );

  Widget _thumb(ColorScheme cs, String? art) {
    if (art != null && art.isNotEmpty) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: SizedBox.square(
          dimension: 40,
          child: artImage(art, size: 40),
        ),
      );
    }
    return _dialogIconBadge(cs, Icons.queue_music_rounded);
  }
}

Widget _dialogIconBadge(ColorScheme cs, IconData icon) => Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: cs.secondaryContainer.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(12),
      ),
      alignment: Alignment.center,
      child: Icon(icon, size: 20, color: cs.onSecondaryContainer),
    );
