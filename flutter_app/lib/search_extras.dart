import 'dart:async';
import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'ambient_pulse.dart';
import 'anim_settings.dart' show AnimationQuality, animQuality;
import 'art.dart' show artImage;
import 'artist_page.dart' show showTrackMenu;
import 'audio.dart' show PolyAudioHandler;
import 'i18n.dart' show tr;
import 'main.dart'
    show
        audio,
        peekAmbientCoverGlow,
        resolveAmbientCoverGlow;
import 'settings_page.dart' show tick;
import 'silk_wave.dart' show PolySilkWave;
import 'src/rust/api/core.dart';
import 'theme.dart' show isFlowSurfacePreset;

PolyAudioHandler? _safeLyricHitAudio() {
  try {
    return audio;
  } catch (_) {
    return null;
  }
}

/// Shared borderless ambient spotlight card («Luz de seda») used by both
/// [LyricHitCard] (square track cover) and artist search matches (circular
/// artist avatar) on desktop and mobile.
///
/// Renders zero hard box borders: a feathered dual-lobe radial glow anchored
/// behind the left artwork/avatar and right action button, plus a 3-layer silk
/// audio wave that dissolves smoothly into the app background. Motion is driven
/// solely by [AmbientPulse] via a repaint [ValueNotifier] so zero widget
/// rebuilds occur per frame and GPU usage drops to 0% when motion is disabled
/// or in widget tests.
class SearchSpotlightCard extends StatefulWidget {
  const SearchSpotlightCard({
    super.key,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.artworkUrl,
    this.circularArtwork = false,
    this.fallbackIcon = Icons.music_note_rounded,
    this.isPlaying = false,
    this.onLongPress,
    this.onSecondaryTap,
    this.onMenuTap,
    this.onPlayTap,
    this.playTooltip,
    this.bottomMargin = 10,
  });

  final String title;
  final String subtitle;
  final String? artworkUrl;
  final bool circularArtwork;
  final IconData fallbackIcon;
  final bool isPlaying;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onSecondaryTap;
  final VoidCallback? onMenuTap;
  final VoidCallback? onPlayTap;
  final String? playTooltip;
  final double bottomMargin;

  @override
  State<SearchSpotlightCard> createState() => _SearchSpotlightCardState();
}

class _SearchSpotlightCardState extends State<SearchSpotlightCard> {
  final ValueNotifier<double> _phase = ValueNotifier<double>(0.65);

  bool _hovered = false;
  bool _pulseSubscribed = false;
  Color? _coverGlow;
  String? _coverKey;

  @override
  void initState() {
    super.initState();
    _resolveCoverGlow();
    animQuality.addListener(_onAnimQualityChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncPulse();
  }

  @override
  void didUpdateWidget(covariant SearchSpotlightCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isPlaying != widget.isPlaying) {
      _syncPulse();
    }
    if (oldWidget.artworkUrl != widget.artworkUrl) {
      _resolveCoverGlow();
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
    animQuality.removeListener(_onAnimQualityChanged);
    _phase.dispose();
    super.dispose();
  }

  void _onAnimQualityChanged() {
    if (!mounted) return;
    _syncPulse();
    setState(() {});
  }

  void _resolveCoverGlow() {
    final url = widget.artworkUrl;
    _coverKey = url;
    if (url == null || url.isEmpty) {
      _coverGlow = null;
      return;
    }
    final cached = peekAmbientCoverGlow(url);
    if (cached != null) {
      _coverGlow = cached;
      return;
    }
    if (AmbientPulse.isWidgetTest) return;
    unawaited(
      resolveAmbientCoverGlow(url).then((vivid) {
        if (vivid != null && mounted && _coverKey == url && _coverGlow != vivid) {
          setState(() => _coverGlow = vivid);
        }
      }),
    );
  }

  bool _shouldAnimate() {
    if (!mounted || AmbientPulse.isWidgetTest) return false;
    if (animQuality.value == AnimationQuality.off) return false;
    if (MediaQuery.disableAnimationsOf(context)) return false;
    if (!TickerMode.valuesOf(context).enabled) return false;
    return true;
  }

  void _syncPulse() {
    final animate = _shouldAnimate() && widget.isPlaying;
    if (!animate) {
      _unsubscribePulse();
      return;
    }
    if (_pulseSubscribed) return;
    AmbientPulse.instance.subscribe(_onPulse, highRate: true);
    _pulseSubscribed = true;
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
    _phase.value += AmbientPulse.instance.lastDtSec * 1.55;
  }

  Widget _buildArtwork(ColorScheme cs, Color auraColor, double size, double radius) {
    final isFlow = isFlowSurfacePreset();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final flowInk = isDark ? const Color(0xFFF6F6F8) : const Color(0xFF101012);
    final artwork = widget.artworkUrl;
    final canLoad = artwork != null &&
        artwork.isNotEmpty &&
        !AmbientPulse.isWidgetTest &&
        (artwork.startsWith('https://') ||
            artwork.startsWith('http://') ||
            artwork.startsWith('file://') ||
            artwork.startsWith('/'));
    final borderRadius = BorderRadius.circular(widget.circularArtwork ? size * 0.5 : radius);
    final inner = canLoad
        ? SizedBox.square(
            dimension: size,
            child: artImage(artwork, size: size),
          )
        : Container(
            width: size,
            height: size,
            color: isFlow
                ? (isDark ? const Color(0xFF151519) : const Color(0xFFE4E2DA))
                : (widget.circularArtwork
                    ? Color.alphaBlend(cs.primary.withValues(alpha: 0.24), cs.surfaceContainerHigh)
                    : cs.surfaceContainerHigh),
            child: Icon(
              widget.fallbackIcon,
              size: size * 0.46,
              color: isFlow
                  ? flowInk.withValues(alpha: 0.72)
                  : (widget.circularArtwork ? cs.primary : cs.onSurfaceVariant),
            ),
          );

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: widget.circularArtwork ? BoxShape.circle : BoxShape.rectangle,
        borderRadius: widget.circularArtwork ? null : borderRadius,
        border: isFlow
            ? Border.all(
                color: flowInk.withValues(alpha: isDark ? 0.14 : 0.11),
                width: 1,
              )
            : null,
        boxShadow: isFlow
            ? [
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.34 : 0.12),
                  blurRadius: 14,
                  offset: const Offset(0, 6),
                ),
              ]
            : [
                BoxShadow(
                  color: auraColor.withValues(alpha: widget.isPlaying ? 0.44 : 0.28),
                  blurRadius: widget.isPlaying ? 24 : 18,
                  spreadRadius: -2,
                ),
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.40),
                  blurRadius: 16,
                  offset: const Offset(0, 7),
                ),
              ],
      ),
      child: widget.circularArtwork
          ? ClipOval(child: inner)
          : ClipRRect(borderRadius: borderRadius, child: inner),
    );
  }

  Widget _buildPlayButton(ColorScheme cs, bool isDark, double size) {
    final isFlow = isFlowSurfacePreset();
    final btnBg = isFlow
        ? (isDark ? Colors.white : const Color(0xFF101012))
        : cs.primary;
    final btnFg = isFlow
        ? (isDark ? Colors.black : const Color(0xFFF4F3EE))
        : cs.onPrimary;
    final playing = widget.isPlaying;
    final animated = _shouldAnimate();
    final radius = playing
        ? size * 0.32
        : (_hovered ? size * 0.36 : size * 0.5);
    final btn = SizedBox(
      width: size + 8,
      height: size + 8,
      child: Stack(
        alignment: Alignment.center,
        clipBehavior: Clip.none,
        children: [
          if (playing && animated)
            Positioned.fill(
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: _LyricPlayRingPainter(
                    phase: _phase,
                    color: btnBg,
                    buttonSize: size,
                    cornerRadius: radius,
                  ),
                ),
              ),
            ),
          AnimatedContainer(
            duration: animated
                ? const Duration(milliseconds: 240)
                : Duration.zero,
            curve: Curves.easeOutBack,
            width: size,
            height: size,
            decoration: BoxDecoration(
              color: btnBg,
              borderRadius: BorderRadius.circular(radius),
              boxShadow: isFlow
                  ? null
                  : [
                      BoxShadow(
                        color: cs.primary.withValues(alpha: isDark ? 0.44 : 0.28),
                        blurRadius: 16,
                        spreadRadius: -4,
                        offset: const Offset(0, 6),
                      ),
                    ],
            ),
            child: Material(
              type: MaterialType.transparency,
              borderRadius: BorderRadius.circular(radius),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: widget.onPlayTap,
                customBorder: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(radius),
                ),
                child: Center(
                  child: AnimatedSwitcher(
                    duration: animated
                        ? const Duration(milliseconds: 180)
                        : Duration.zero,
                    transitionBuilder: (child, anim) => ScaleTransition(
                      scale: anim,
                      child: FadeTransition(opacity: anim, child: child),
                    ),
                    child: Icon(
                      playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                      key: ValueKey<bool>(playing),
                      size: size * 0.52,
                      color: btnFg,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
    if (widget.playTooltip != null) {
      return Tooltip(message: widget.playTooltip!, child: btn);
    }
    return btn;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    final accentPrimary = cs.primary;
    final deepGlow = _coverGlow != null
        ? Color.lerp(cs.primaryContainer, _coverGlow!, 0.28)!
        : cs.primaryContainer;

    return Padding(
      padding: EdgeInsets.only(bottom: widget.bottomMargin),
      child: MouseRegion(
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
          onLongPress: widget.onLongPress,
          onSecondaryTapDown:
              widget.onSecondaryTap != null ? (_) => widget.onSecondaryTap!() : null,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final maxW = constraints.maxWidth.isFinite
                  ? constraints.maxWidth
                  : MediaQuery.sizeOf(context).width;
              final wide = maxW >= 560;
              final coverSize = wide ? 58.0 : 48.0;
              final coverRadius = wide ? 14.0 : 12.0;
              final playSize = wide ? 46.0 : 42.0;

              final isFlow = isFlowSurfacePreset();
              final flowInk =
                  isDark ? const Color(0xFFF6F6F8) : const Color(0xFF101012);
              final flowHairline =
                  flowInk.withValues(alpha: isDark ? 0.085 : 0.09);

              return DecoratedBox(
                decoration: isFlow
                    ? BoxDecoration(
                        color: _hovered
                            ? flowInk.withValues(alpha: 0.036)
                            : Colors.transparent,
                        border: Border(
                          bottom: BorderSide(color: flowHairline, width: 1),
                        ),
                      )
                    : const BoxDecoration(),
                child: Stack(
                  children: [
                    if (!isFlow)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: PolySilkWave(
                            showGlow: true,
                            showStrands: true,
                            boosted: widget.isPlaying,
                            hovered: _hovered,
                            deepGlowOverride: deepGlow,
                            isPlayingOverride: widget.isPlaying ? true : null,
                          ),
                        ),
                      ),
                    Padding(
                      padding: wide
                          ? const EdgeInsets.fromLTRB(12, 13, 10, 13)
                          : const EdgeInsets.fromLTRB(6, 10, 4, 10),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          _buildArtwork(cs, accentPrimary, coverSize, coverRadius),
                          SizedBox(width: wide ? 14 : 11),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  widget.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: wide ? 18.5 : 16,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: -0.25,
                                    height: 1.2,
                                    color: isFlow ? flowInk : cs.onSurface,
                                  ),
                                ),
                                if (widget.subtitle.isNotEmpty) ...[
                                  SizedBox(height: wide ? 3 : 2),
                                  Text(
                                    widget.subtitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: wide ? 13.5 : 12.5,
                                      fontWeight: FontWeight.w500,
                                      color: isFlow
                                          ? flowInk.withValues(
                                              alpha: isDark ? 0.54 : 0.56,
                                            )
                                          : cs.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          if (widget.onMenuTap != null) ...[
                            SizedBox(width: wide ? 10 : 4),
                            IconButton(
                              tooltip: tr('Mais'),
                              onPressed: widget.onMenuTap,
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints.tightFor(
                                width: 36,
                                height: 36,
                              ),
                              icon: Icon(
                                Icons.more_vert_rounded,
                                size: 20,
                                color: isFlow
                                    ? flowInk.withValues(
                                        alpha: isDark ? 0.54 : 0.56,
                                      )
                                    : cs.onSurfaceVariant,
                              ),
                            ),
                          ],
                          if (widget.onPlayTap != null) ...[
                            SizedBox(
                              width: widget.onMenuTap != null
                                  ? (wide ? 4 : 2)
                                  : (wide ? 12 : 8),
                            ),
                            _buildPlayButton(cs, isDark, playSize),
                          ] else ...[
                            const SizedBox(width: 8),
                            Icon(
                              Icons.chevron_right_rounded,
                              size: 24,
                              color: isFlow
                                  ? flowInk.withValues(
                                      alpha: isDark ? 0.54 : 0.56,
                                    )
                                  : cs.onSurfaceVariant,
                            ),
                          ],
                        ],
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

/// Borderless ambient spotlight card for lyric-matched search hits.
class LyricHitCard extends StatefulWidget {
  const LyricHitCard({
    super.key,
    required this.track,
    required this.line,
    required this.query,
    this.isPlayingOverride,
    this.onPlayTap,
    this.onMenuTap,
  });

  final Track track;
  final String line;
  final String query;
  final bool? isPlayingOverride;
  final VoidCallback? onPlayTap;
  final VoidCallback? onMenuTap;

  @override
  State<LyricHitCard> createState() => _LyricHitCardState();
}

class _LyricHitCardState extends State<LyricHitCard> {
  bool _isCurrent = false;
  bool _isPlaying = false;
  StreamSubscription<MediaItem?>? _mediaSub;
  StreamSubscription<bool>? _playSub;

  bool get _effectivePlaying => widget.isPlayingOverride ?? (_isCurrent && _isPlaying);

  @override
  void initState() {
    super.initState();
    _syncAudioState();
    _hookAudio();
  }

  @override
  void didUpdateWidget(covariant LyricHitCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.track.url != widget.track.url ||
        oldWidget.track.id != widget.track.id ||
        oldWidget.track.source != widget.track.source ||
        oldWidget.isPlayingOverride != widget.isPlayingOverride) {
      _syncAudioState();
    }
  }

  @override
  void dispose() {
    _mediaSub?.cancel();
    _playSub?.cancel();
    super.dispose();
  }

  void _syncAudioState() {
    final h = _safeLyricHitAudio();
    final cur = h?.current;
    final t = widget.track;
    final curMatch = cur != null &&
        (cur.url == t.url ||
            (cur.source.isNotEmpty &&
                cur.id.isNotEmpty &&
                cur.source == t.source &&
                cur.id == t.id));
    _isCurrent = curMatch;
    _isPlaying = curMatch && (h?.player.playing ?? false);
  }

  void _hookAudio() {
    final h = _safeLyricHitAudio();
    if (h == null) return;
    _mediaSub = h.mediaItem.listen((_) {
      if (!mounted) return;
      final prevCur = _isCurrent;
      final prevPlay = _isPlaying;
      _syncAudioState();
      if (prevCur != _isCurrent || prevPlay != _isPlaying) setState(() {});
    });
    _playSub = h.player.playingStream.listen((_) {
      if (!mounted) return;
      final prevPlay = _isPlaying;
      _syncAudioState();
      if (prevPlay != _isPlaying) setState(() {});
    });
  }

  void _handlePlayTap() {
    tick();
    if (widget.onPlayTap != null) {
      widget.onPlayTap!();
      return;
    }
    final h = _safeLyricHitAudio();
    if (h == null) return;
    if (_isCurrent) {
      _isPlaying ? h.pause() : h.play();
    } else {
      h.playList([widget.track], 0);
    }
  }

  void _handleMenuTap() {
    tick();
    if (widget.onMenuTap != null) {
      widget.onMenuTap!();
      return;
    }
    showTrackMenu(context, widget.track);
  }

  @override
  Widget build(BuildContext context) => SearchSpotlightCard(
    title: widget.track.title,
    subtitle: widget.track.artist,
    artworkUrl: widget.track.artwork,
    circularArtwork: false,
    fallbackIcon: Icons.music_note_rounded,
    isPlaying: _effectivePlaying,
    onTap: _handlePlayTap,
    onLongPress: _handleMenuTap,
    onSecondaryTap: _handleMenuTap,
    onMenuTap: _handleMenuTap,
    onPlayTap: _handlePlayTap,
  );
}

class _LyricPlayRingPainter extends CustomPainter {
  _LyricPlayRingPainter({
    required this.phase,
    required this.color,
    required this.buttonSize,
    required this.cornerRadius,
  }) : super(repaint: phase);

  final ValueNotifier<double> phase;
  final Color color;
  final double buttonSize;
  final double cornerRadius;

  @override
  void paint(Canvas canvas, Size size) {
    final cycle = (phase.value * 0.35) % 1.0;
    final eased = Curves.easeOut.transform(cycle);
    final expand = 2.0 + eased * 10.0;
    final alpha = ((1.0 - eased) * 0.52).clamp(0.0, 0.52);
    if (alpha <= 0.01) return;

    final rect = Rect.fromCenter(
      center: Offset(size.width * 0.5, size.height * 0.5),
      width: buttonSize + expand,
      height: buttonSize + expand,
    );
    final rrect = RRect.fromRectAndRadius(
      rect,
      Radius.circular(cornerRadius + expand * 0.35),
    );
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..color = color.withValues(alpha: alpha);
    canvas.drawRRect(rrect, paint);
  }

  @override
  bool shouldRepaint(covariant _LyricPlayRingPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.buttonSize != buttonSize ||
      oldDelegate.cornerRadius != cornerRadius;
}
