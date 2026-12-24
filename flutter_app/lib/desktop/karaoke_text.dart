import 'dart:async';
import 'dart:ui' show Gradient, ImageFilter;

import 'package:flutter/material.dart' hide Gradient;
import 'package:flutter/scheduler.dart' show Ticker;

import '../word_lyrics.dart' show LyricWord;
import 'lyric_motion.dart';

/// A lyric line whose words light up as they are sung and fade back once it's over.
class KaraokeText extends StatefulWidget {
  const KaraokeText({
    super.key,
    required this.text,
    this.words = const [],
    required this.lineStart,
    required this.active,
    required this.style,
    required this.dim,
    required this.position,
    required this.playing,
    required this.playingChanges,
    required this.seeks,
    this.textAlign = TextAlign.start,
    this.sweep = true,
  });

  final String text;

  /// Empty when only the line is timed: its words then fade in one after the other.
  final List<LyricWord> words;
  final double lineStart;
  final bool active;

  /// Style of the sung words; the others take the [dim] colour.
  final TextStyle style;
  final Color dim;

  /// Where the song is, in seconds of the lyrics.
  final double Function() position;
  final bool Function() playing;
  final Stream<bool>? playingChanges;
  final Stream<Object?>? seeks;
  final TextAlign textAlign;

  /// Fills each word gradually, letter by letter; otherwise it lights up whole.
  final bool sweep;

  @override
  State<KaraokeText> createState() => _KaraokeTextState();
}

class _KaraokeTextState extends State<KaraokeText> with TickerProviderStateMixin {
  late final Ticker _ticker = createTicker((_) => _update());
  late final ValueNotifier<double> _now = ValueNotifier(widget.position());

  /// How lit the sung words are: fades once the line is over.
  late final AnimationController _lit = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 500),
    value: widget.active ? 1 : 0,
  )..addStatusListener((s) {
      if (s == AnimationStatus.dismissed && mounted) setState(() {});
    });
  StreamSubscription<bool>? _playingSub;
  StreamSubscription<Object?>? _seekSub;

  void _update() => _now.value = widget.position();

  void _run(bool playing) {
    if (playing && !_ticker.isActive) unawaited(_ticker.start());
    if (!playing) _ticker.stop();
  }

  void _follow() {
    _update();
    _playingSub = widget.playingChanges?.listen(_run);
    _seekSub = widget.seeks?.listen((_) => _update());
    _run(widget.playing());
  }

  void _unfollow() {
    _playingSub?.cancel();
    _seekSub?.cancel();
    _ticker.stop();
  }

  @override
  void initState() {
    super.initState();
    if (widget.active) _follow();
  }

  @override
  void didUpdateWidget(KaraokeText old) {
    super.didUpdateWidget(old);
    if (widget.active == old.active) return;
    if (widget.active) {
      _lit.value = 1;
      _follow();
    } else {
      _unfollow();
      widget.sweep ? _lit.reverse() : _lit.value = 0;
    }
  }

  @override
  void dispose() {
    _unfollow();
    _ticker.dispose();
    _lit.dispose();
    _now.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = DefaultTextStyle.of(context).style.merge(widget.style);
    final text = widget.words.isEmpty
        ? widget.text
        : widget.words.map((w) => w.text).join().trimRight();
    final scaler = MediaQuery.textScalerOf(context);
    final painted = widget.active || _lit.value > 0;
    final plain = Text(
      text,
      textAlign: widget.textAlign,
      textScaler: scaler,
      // The painter draws every word, moving; this keeps the place and the semantics.
      style: style.copyWith(color: painted ? const Color(0x00000000) : widget.dim),
    );
    TextPainter ink(Color color) => TextPainter(
          text: TextSpan(text: text, style: style.copyWith(color: color)),
          textAlign: widget.textAlign,
          textDirection: Directionality.of(context),
          textScaler: scaler,
        );
    return CustomPaint(
      foregroundPainter: !painted
          ? null
          : _KaraokePainter(
              now: _now,
              lit: _lit,
              active: widget.active,
              text: text,
              words: widget.words,
              lineStart: widget.lineStart,
              sweep: widget.sweep,
              bright: ink(style.color ?? const Color(0xFFFFFFFF)),
              dim: ink(widget.dim),
              em: scaler.scale(style.fontSize ?? 14),
            ),
      child: plain,
    );
  }
}

/// A word, or a syllable of one, with the boxes of its letters.
class _Word {
  _Word(this.start, this.seconds, this.letters, this.rtl, this.group);

  final double start;
  final double seconds;
  final List<Rect> letters;
  final bool rtl;

  /// Index of the first syllable of the same word.
  final int group;
}

/// Letters that join: they are lit as one, so none is cut from its neighbours.
final RegExp _joining = RegExp(r'[\u0590-\u08FF\u0900-\u0DFF]');

class _KaraokePainter extends CustomPainter {
  _KaraokePainter({
    required this.now,
    required this.lit,
    required this.active,
    required this.text,
    required this.words,
    required this.lineStart,
    required this.sweep,
    required this.bright,
    required this.dim,
    required this.em,
  }) : super(repaint: Listenable.merge([now, lit]));

  final ValueNotifier<double> now;
  final Animation<double> lit;
  final bool active;
  final String text;
  final List<LyricWord> words;
  final double lineStart;
  final bool sweep;
  final TextPainter bright;
  final TextPainter dim;
  final double em;

  List<_Word> _laidOut = const [];
  double _width = -1;

  void _layout(double width) {
    if (width == _width) return;
    _width = width;
    for (final p in [bright, dim]) {
      p.layout(minWidth: width, maxWidth: width + 0.5);
    }
    final out = <_Word>[];
    var at = 0;
    var group = 0;
    void add(String word, double start, double seconds) {
      final shown = word.trimRight();
      final joined = _joining.hasMatch(shown);
      final letters = <Rect>[];
      var rtl = false;
      var from = at;
      for (final letter in joined ? [shown] : shown.characters) {
        for (final b in bright.getBoxesForSelection(
          TextSelection(baseOffset: from, extentOffset: from + letter.length),
        )) {
          letters.add(b.toRect());
          rtl |= b.direction == TextDirection.rtl;
        }
        from += letter.length;
      }
      out.add(_Word(start, seconds, letters, rtl, group));
      at += word.length;
      if (word.length != shown.length) group = out.length;
    }

    if (words.isEmpty) {
      final parts = RegExp(r'\S+\s*').allMatches(text).toList();
      for (var i = 0; i < parts.length; i++) {
        at = parts[i].start;
        add(parts[i][0]!, lineStart + i * 0.05, 0);
      }
    } else {
      for (final w in words) {
        add(w.text, w.start, w.end - w.start);
      }
    }
    _laidOut = out;
  }

  @override
  void paint(Canvas canvas, Size size) {
    _layout(size.width);
    for (final w in _laidOut) {
      if (w.letters.isNotEmpty) _paintWord(canvas, w);
    }
  }

  void _paintWord(Canvas canvas, _Word w) {
    final e = now.value - w.start;
    // Room for what hangs out of the letters' boxes and for the glow.
    final box = w.letters.reduce((a, b) => a.expandToInclude(b)).inflate(em * 0.6);
    final timed = words.isNotEmpty;
    final moves = active && sweep && timed && !w.rtl;

    canvas.save();
    if (moves) {
      final first = _laidOut[w.group];
      final pop = wordPop(now.value - first.start);
      if (pop.stretch != 1) {
        final center = box.center.dx;
        canvas.translate(center + pop.shift * em, 0);
        canvas.scale(pop.stretch, 1);
        canvas.translate(-center, 0);
      }
    }

    void letters(TextPainter ink) {
      final n = w.letters.length;
      // Letters that haven't moved yet share one clip.
      final still = Path();
      for (var i = 0; i < n; i++) {
        final r = w.letters[i];
        final f = moves ? letterFloat(e, w.seconds, i, n) : (lift: 0.0, scale: 1.0);
        final clip = Rect.fromLTRB(
          // The ends of a word have no neighbour to cut into.
          i == 0 ? r.left - em * 0.2 : r.left,
          r.top - em * 0.1,
          i == n - 1 ? r.right + em * 0.2 : r.right,
          r.bottom + em * 0.1,
        );
        if (f.lift == 0 && f.scale == 1) {
          still.addRect(clip);
          continue;
        }
        canvas.save();
        canvas.translate(r.center.dx, r.center.dy - f.lift * em);
        canvas.scale(f.scale);
        canvas.translate(-r.center.dx, -r.center.dy);
        canvas.clipRect(clip);
        ink.paint(canvas, Offset.zero);
        canvas.restore();
      }
      canvas.save();
      canvas.clipPath(still);
      ink.paint(canvas, Offset.zero);
      canvas.restore();
    }

    letters(dim);

    var alpha = e < 0 && !(timed && sweep) ? 0.0 : lit.value;
    if (!timed && sweep) alpha *= Curves.ease.transform((e / 0.33).clamp(0.0, 1.0));
    final reach = timed && sweep ? wordSweep(e, w.seconds) : (from: 2.0, to: 2.0);
    if (alpha > 0 && reach.to > 0 && e >= -w.seconds * 0.1) {
      void highlighted() {
        if (alpha == 1 && reach.from >= 1) return letters(bright);
        canvas.saveLayer(box, Paint()..color = Color.fromRGBO(0, 0, 0, alpha));
        letters(bright);
        if (reach.from < 1) _mask(canvas, w, reach, box);
        canvas.restore();
      }

      final glow = active && sweep ? wordGlow(e, timed ? w.seconds : 0) * em : 0.0;
      if (glow > 0.2) {
        canvas.saveLayer(
          box,
          Paint()
            ..color = const Color.fromRGBO(0, 0, 0, 0.5)
            ..imageFilter = ImageFilter.blur(sigmaX: glow / 2, sigmaY: glow / 2),
        );
        highlighted();
        canvas.restore();
      }
      highlighted();
    }
    canvas.restore();
  }

  /// Keeps what is drawn lit up to `reach`, one row of letters at a time.
  void _mask(Canvas canvas, _Word w, ({double from, double to}) reach, Rect box) {
    final n = w.letters.length;
    var i = 0;
    while (i < n) {
      final first = i;
      while (i + 1 < n && (w.letters[i + 1].top - w.letters[first].top).abs() < 2) {
        i++;
      }
      final row = w.letters.sublist(first, i + 1);
      i++;
      // Where fraction [v] of the word falls on this row.
      double x(double v) {
        final at = v * n - first;
        final k = at.floor().clamp(0, row.length - 1);
        final r = row[k];
        final along = (at - k) * r.width;
        return w.rtl ? r.right - along : r.left + along;
      }

      final from = x(reach.from);
      final to = x(reach.to) + (w.rtl ? -1 : 1);
      canvas.drawRect(
        Rect.fromLTRB(box.left, row.first.top - em * 0.1, box.right, row.first.bottom + em * 0.1),
        Paint()
          ..blendMode = BlendMode.dstIn
          ..shader = Gradient.linear(
            Offset(from, 0),
            Offset(to, 0),
            const [Color(0xFF000000), Color(0x00000000)],
          )
          ..isAntiAlias = false,
      );
    }
  }

  @override
  bool shouldRepaint(_KaraokePainter old) => true;
}
