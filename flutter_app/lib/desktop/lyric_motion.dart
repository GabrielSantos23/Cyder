// How synced lyrics move: which lines are lit, when the view scrolls and how each line and
// letter eases. Follows cyder's renderer, itself a port of Better Lyrics.
import 'dart:math' as math;

import 'package:flutter/animation.dart';

import '../src/rust/api/library.dart' show LyricLine;
import '../word_lyrics.dart' show LyricWord, WordLine, hasWordTiming;

/// The view scrolls to a line this long before it is sung.
const double lyricScrollLead = 0.5;

/// A line starting this soon after the one scrolled to is scrolled to along with it.
const double _scrollTogether = 0.54;

/// Where the line being sung sits, as a fraction of the view's height.
const double lyricAnchor = 0.37;

/// After the reader scrolls, the view stays for this long.
const Duration lyricReaderPause = Duration(seconds: 25);

const Cubic lyricScrollCurve = Cubic(0.86, 0, 0.2, 1);

/// Lyrics are shown this far ahead of the sound.
double lyricLead(List<LyricLine> lines) => hasWordTiming(lines) ? 0.150 : 0.115;

/// When line [i] stops being lit: at the next one, or at its own last word.
double _lineEnd(List<LyricLine> lines, int i) {
  final line = lines[i];
  // Lines at the same time are one line and its translation.
  var next = i + 1;
  while (next < lines.length && lines[next].timeSec - line.timeSec <= 0.04) {
    next++;
  }
  final start = next < lines.length ? lines[next].timeSec : double.infinity;
  return line is WordLine ? math.max(start, line.endSec + 0.05) : start;
}

/// The lines being sung at [t].
List<int> litLines(List<LyricLine> lines, double t) => [
      for (var i = 0; i < lines.length && lines[i].timeSec <= t; i++)
        if (t < _lineEnd(lines, i)) i,
    ];

/// The lines the view should be at, at [t] (already [lyricScrollLead] ahead).
List<int> scrollLines(List<LyricLine> lines, double t) => [
      for (var i = 0; i < lines.length && lines[i].timeSec - _scrollTogether <= t; i++)
        if (t < _lineEnd(lines, i)) i,
    ];

/// The next moment after [t] when [litLines] or [scrollLines] may change.
double? nextLyricChange(List<LyricLine> lines, double t) {
  double? next;
  for (var i = 0; i < lines.length; i++) {
    final start = lines[i].timeSec;
    for (final at in [start - lyricScrollLead, start, _lineEnd(lines, i)]) {
      if (at > t && at.isFinite && at < (next ?? double.infinity)) next = at;
    }
  }
  return next;
}

/// Silences longer than five seconds become a ♪ line that fills while they last.
List<LyricLine> withBreaks(List<LyricLine> lines) {
  if (!hasWordTiming(lines)) return lines;
  WordLine gap(double start, double end) =>
      WordLine(timeSec: start, text: '♪', words: [LyricWord(start, end, '♪')]);
  final out = <LyricLine>[];
  var sungUntil = 0.0;
  for (final line in lines) {
    if (line.timeSec - sungUntil > 5) out.add(gap(sungUntil, line.timeSec));
    out.add(line);
    // A line without word times is taken to last until the next one.
    sungUntil = line is WordLine && line.words.isNotEmpty
        ? math.max(sungUntil.isFinite ? sungUntil : 0, line.endSec)
        : double.infinity;
  }
  return out;
}

/// Seconds a line [rel] places from the one scrolled to takes to reach its new place:
/// those the scroll comes from arrive together, the others trail.
double lyricScrollSeconds(int rel, double delta) {
  final i = rel.abs();
  final leading = delta < 0 ? rel > 0 : rel < 0;
  return leading
      ? (750 + math.min(i, 6) * 20) / 1000
      : (750 + math.log(i + 2) * 80 + (i + 1) * 20) / 1000;
}

/// One scroll: the view is already at its new place and every line eases there from
/// [delta] pixels away.
class LyricScroll {
  LyricScroll(this.delta, this.line);

  final double delta;
  final int line;

  /// Set on the first frame.
  Duration? start;

  double offsetOf(int i, Duration now) {
    final passed = (now - (start ?? now)).inMicroseconds / 1e6;
    final p = (passed / lyricScrollSeconds(i - line, delta)).clamp(0.0, 1.0);
    return delta * (1 - lyricScrollCurve.transform(p));
  }
}

// ---- words

/// Seconds a letter floats for, at least, and the share of it spent going up.
const double _floatSeconds = 0.9;
const double _crest = 0.4;

/// Words held longer than this swell.
const double _longWord = 1.5;

/// The lit gradient over a word [seconds] long, [e] seconds after it started: lit before
/// `from`, dim after `to`, in fractions of the word.
({double from, double to}) wordSweep(double e, double seconds) {
  final p = seconds <= 0 ? 1.0 : ((e + seconds * 0.1) / (seconds * 1.6)).clamp(0.0, 1.0);
  return (from: -0.2 + 1.6 * p, to: -0.1 + 1.6 * p);
}

/// How far (em) and how much bigger letter [i] of [n] is.
({double lift, double scale}) letterFloat(double e, double seconds, int i, int n) {
  var from = 0.0;
  var lasts = _floatSeconds;
  if (seconds > 0) {
    final sweep = seconds * 1.6;
    final begin = (sweep * (i / n + 0.1) / 1.6).clamp(0.0, sweep);
    final finish = (sweep * ((i + 1) / n + 0.2) / 1.6).clamp(0.0, sweep);
    from = begin - seconds * 0.1;
    final rise = math.max(finish - begin, 0.001);
    if (rise > _floatSeconds * _crest) {
      lasts = rise / _crest;
    } else {
      from += rise - _floatSeconds * _crest;
    }
  }
  final p = ((e - from) / lasts).clamp(0.0, 1.0);
  final peak = seconds > _longWord ? 1.11 : 1.0;
  if (p < _crest) {
    final k = Curves.easeInOut.transform(p / _crest);
    return (lift: 0.05 * k, scale: 1 + (peak - 1) * k);
  }
  final k = Curves.easeOut.transform((p - _crest) / (1 - _crest));
  return (lift: 0.05 - 0.03 * k, scale: peak + (1 - peak) * k);
}

/// Glow (em) and strength around a word being sung, gone a little after it.
double wordGlow(double e, double seconds) {
  final lasts = math.max(seconds * 1.2, 1.2);
  return e < 0 || e >= lasts ? 0 : 0.27 * (1 - Curves.ease.transform(e / lasts));
}

/// The small sideways pop of a word as it starts: shift (em) and stretch.
({double shift, double stretch}) wordPop(double e) {
  if (e < 0 || e >= 1) return (shift: 0, stretch: 1);
  final p = Curves.ease.transform(e);
  if (p < 0.125) return (shift: 0.05 * p / 0.125, stretch: 1 + 0.025 * p / 0.125);
  if (p >= 0.75) return (shift: 0, stretch: 1);
  final k = 1 - Curves.easeInOut.transform((p - 0.125) / 0.625);
  return (shift: 0.05 * k, stretch: 1 + 0.025 * k);
}
