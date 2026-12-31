part of 'desktop_player_bar.dart';

const Size miniPlayerSize = Size(360, 112);

/// Shows the small player instead of [child] while the window is the mini player.
/// The app stays alive underneath at its own size, so it comes back as it was.
class MiniPlayerHost extends StatefulWidget {
  const MiniPlayerHost({super.key, required this.child});

  final Widget child;

  @override
  State<MiniPlayerHost> createState() => _MiniPlayerHostState();
}

class _MiniPlayerHostState extends State<MiniPlayerHost> {
  Size _full = Size.zero;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
        valueListenable: WinPlatformService.instance.miniPlayer,
        builder: (context, mini, _) {
          final media = MediaQuery.of(context);
          if (!mini) _full = media.size;
          return Stack(
            fit: StackFit.expand,
            children: [
              Offstage(
                offstage: mini,
                child: TickerMode(
                  enabled: !mini,
                  child: OverflowBox(
                    alignment: Alignment.topLeft,
                    minWidth: _full.width,
                    maxWidth: _full.width,
                    minHeight: _full.height,
                    maxHeight: _full.height,
                    child: MediaQuery(
                      data: media.copyWith(size: _full),
                      child: widget.child,
                    ),
                  ),
                ),
              ),
              // Tooltips need an overlay, and the app's own is hidden.
              if (mini) Overlay.wrap(child: const DesktopMiniPlayer()),
            ],
          );
        },
      );
}

class DesktopMiniPlayer extends StatelessWidget {
  const DesktopMiniPlayer({super.key});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final win = WinPlatformService.instance;
    final handler = _safeAudio();
    return Material(
      color: DesktopTokens.solidSurface(context),
      child: StreamBuilder<MediaItem?>(
        stream: handler?.mediaItem,
        builder: (context, _) {
          final track = handler?.current;
          final art = track?.artwork ?? '';
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: miniPlayerSize.height,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (art.isNotEmpty)
                      _playingCover(handler, track, art, miniPlayerSize.height)
                    else
                      ColoredBox(
                        color: cs.onSurface.withValues(alpha: 0.08),
                        child: Icon(Icons.music_note_rounded, size: 32, color: cs.onSurfaceVariant),
                      ),
                    const DesktopWindowDragArea(),
                  ],
                ),
              ),
              Expanded(
                child: Stack(
                  children: [
                    const Positioned.fill(child: DesktopWindowDragArea()),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 8, 0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: IgnorePointer(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      const SizedBox(height: 2),
                                      Marquee(
                                        track?.title ?? tr('Nada tocando'),
                                        style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w700,
                                          color: cs.onSurface,
                                        ),
                                      ),
                                      Text(
                                        track?.artist ?? '',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              _BarIconButton(
                                tooltip: tr('Voltar ao tamanho normal'),
                                icon: Icons.open_in_full_rounded,
                                minimalIcon: PolyIconKind.expand,
                                size: 28,
                                iconSize: 15,
                                onPressed: () {
                                  tick();
                                  unawaited(win.setMiniPlayer(false, miniPlayerSize));
                                },
                              ),
                              _BarIconButton(
                                tooltip: tr('Fechar'),
                                icon: Icons.close_rounded,
                                size: 28,
                                iconSize: 16,
                                onPressed: () => unawaited(win.closeWindow()),
                              ),
                            ],
                          ),
                          const Spacer(),
                          _MiniControls(handler: handler, track: track),
                          _MiniProgress(handler: handler),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _MiniControls extends StatelessWidget {
  const _MiniControls({required this.handler, required this.track});

  final PolyAudioHandler? handler;
  final Track? track;

  @override
  Widget build(BuildContext context) {
    final h = track == null ? null : handler;
    return StreamBuilder<PlaybackState>(
      stream: handler?.playbackState,
      builder: (context, state) {
        final playing = state.data?.playing ?? false;
        final busy = switch (state.data?.processingState) {
          AudioProcessingState.loading || AudioProcessingState.buffering => true,
          _ => false,
        };
        void act(Future<void> Function() action) {
          tick();
          unawaited(action());
        }

        return Row(
          children: [
            _BarIconButton(
              tooltip: tr('Faixa anterior'),
              icon: Icons.skip_previous_rounded,
              minimalIcon: PolyIconKind.prev,
              onPressed: h == null ? null : () => act(h.skipToPrevious),
            ),
            Semantics(
              button: true,
              label: playing ? tr('Pausar') : tr('Reproduzir'),
              child: _BarPlayButton(
                playing: playing,
                loading: busy && !playing,
                onPressed: () {
                  if (h != null) act(playing ? h.pause : h.play);
                },
              ),
            ),
            _BarIconButton(
              tooltip: tr('Próxima faixa'),
              icon: Icons.skip_next_rounded,
              minimalIcon: PolyIconKind.next,
              onPressed: h == null ? null : () => act(h.skipToNext),
            ),
            const Spacer(),
            if (track case final t?) _BarFavoriteButton(track: t),
          ],
        );
      },
    );
  }
}

class _MiniProgress extends StatefulWidget {
  const _MiniProgress({required this.handler});

  final PolyAudioHandler? handler;

  @override
  State<_MiniProgress> createState() => _MiniProgressState();
}

class _MiniProgressState extends State<_MiniProgress> {
  double? _dragging;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final player = widget.handler?.player;
    return StreamBuilder<Duration>(
      stream: player?.positionStream,
      builder: (context, _) {
        final total = (player?.duration ?? Duration.zero).inMilliseconds.toDouble();
        final at = (player?.position ?? Duration.zero).inMilliseconds.toDouble();
        return SizedBox(
          height: 18,
          child: SliderTheme(
            data: SliderThemeData(
              trackHeight: 3,
              padding: EdgeInsets.zero,
              activeTrackColor: cs.primary,
              inactiveTrackColor: cs.onSurface.withValues(alpha: 0.16),
              disabledInactiveTrackColor: cs.onSurface.withValues(alpha: 0.16),
              thumbColor: cs.primary,
              overlayShape: SliderComponentShape.noOverlay,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5, elevation: 0, pressedElevation: 0),
              trackShape: const RectangularSliderTrackShape(),
            ),
            child: Slider(
              value: (_dragging ?? at).clamp(0, total),
              max: total,
              semanticFormatterCallback: (v) => _clock(v),
              onChanged: total <= 0 ? null : (v) => setState(() => _dragging = v),
              onChangeEnd: (v) async {
                await widget.handler?.seek(Duration(milliseconds: v.round()));
                if (mounted) setState(() => _dragging = null);
              },
            ),
          ),
        );
      },
    );
  }

  static String _clock(double ms) {
    final s = ms ~/ 1000;
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }
}
