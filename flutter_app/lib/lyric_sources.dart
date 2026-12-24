// Where lyrics come from and in which order: the list the user arranges in settings.
import 'package:flutter/foundation.dart';

import 'src/rust/api/library.dart' show getSetting, setSetting;

enum LyricKind { syllable, word, line, plain }

class LyricSource {
  const LyricSource(this.provider, this.kind, this.name, {this.onByDefault = true});

  final String provider;
  final LyricKind kind;
  final String name;
  final bool onByDefault;

  String get key => '$provider-${kind.name}';
}

const String _settingKey = 'lyric_sources_v1';

/// The default order. [kLyricOriginal] stands for the original's lyrics, from any
/// source, stretched to fit a sped-up or slowed-down edit.
const String kLyricOriginal = 'original';
const List<LyricSource> kLyricSources = [
  LyricSource('better', LyricKind.syllable, 'Better Lyrics'),
  LyricSource('unison', LyricKind.syllable, 'Unison'),
  LyricSource('bini', LyricKind.syllable, 'BiniLyrics'),
  LyricSource('unison', LyricKind.word, 'Unison'),
  LyricSource('qq', LyricKind.word, 'QQ Music (Portato)'),
  LyricSource('netease', LyricKind.word, 'NetEase Cloud Music', onByDefault: false),
  LyricSource('better', LyricKind.line, 'Better Lyrics'),
  LyricSource('unison', LyricKind.line, 'Unison'),
  LyricSource('bini', LyricKind.line, 'BiniLyrics'),
  LyricSource('spotify', LyricKind.line, 'Spotify'),
  LyricSource('lrclib', LyricKind.line, 'LRCLib'),
  LyricSource('musixmatch', LyricKind.line, 'Musixmatch'),
  LyricSource('kugou', LyricKind.line, 'KuGou (Legato)'),
  LyricSource('netease', LyricKind.line, 'NetEase Cloud Music', onByDefault: false),
  LyricSource('ytm', LyricKind.line, 'YouTube Music'),
  LyricSource(kLyricOriginal, LyricKind.line, 'Sincronizada a partir da original'),
  LyricSource('unison', LyricKind.plain, 'Unison'),
  LyricSource('lrclib', LyricKind.plain, 'LRCLib'),
  LyricSource('netease', LyricKind.plain, 'NetEase Cloud Music', onByDefault: false),
  LyricSource('ytm', LyricKind.plain, 'YouTube Music'),
  LyricSource('genius', LyricKind.plain, 'Genius'),
];

typedef LyricSourceList = List<(LyricSource, bool)>;

LyricSourceList _defaults() => [for (final s in kLyricSources) (s, s.onByDefault)];

final ValueNotifier<LyricSourceList> lyricSources = ValueNotifier(_defaults());
Future<void>? _loading;
bool _loaded = false;

/// Reads the saved order once.
Future<void> loadLyricSources() {
  if (_loaded) return Future<void>.value();
  return _loading ??= () async {
    try {
      final raw = await getSetting(key: _settingKey);
      if (raw != null && raw.isNotEmpty) lyricSources.value = decodeLyricSources(raw);
    } catch (_) {
      // No database (unit tests): keep the default order.
    } finally {
      _loaded = true;
    }
  }();
}

Future<void> saveLyricSources(LyricSourceList list) {
  lyricSources.value = list;
  return setSetting(key: _settingKey, value: encodeLyricSources(list));
}

/// Keys in order; `d_` marks the ones turned off.
String encodeLyricSources(LyricSourceList list) =>
    [for (final (s, on) in list) '${on ? '' : 'd_'}${s.key}'].join(',');

LyricSourceList decodeLyricSources(String raw) {
  final out = <(LyricSource, bool)>[];
  for (final part in raw.split(',')) {
    final off = part.startsWith('d_');
    final key = off ? part.substring(2) : part;
    for (final s in kLyricSources) {
      if (s.key == key && !out.any((e) => e.$1 == s)) out.add((s, !off));
    }
  }
  // A source newer than the saved list goes after the one it follows by default.
  for (var i = 0; i < kLyricSources.length; i++) {
    final s = kLyricSources[i];
    if (out.any((e) => e.$1 == s)) continue;
    final at = i == 0 ? 0 : out.indexWhere((e) => e.$1 == kLyricSources[i - 1]) + 1;
    out.insert(at, (s, s.onByDefault));
  }
  return out;
}

/// Place of a source in the user's order, or null when it is off. Lyrics of a kind the
/// source has no row for go last while any of its rows is on.
int? lyricSourceRank(String provider, LyricKind kind) {
  final list = lyricSources.value;
  final i = list.indexWhere((e) => e.$1.provider == provider && e.$1.kind == kind);
  if (i >= 0) return list[i].$2 ? i : null;
  return bestLyricSourceRank(provider) == null ? null : list.length;
}

/// The best place [provider] could take, or null when all its rows are off.
int? bestLyricSourceRank(String provider) {
  final i = lyricSources.value.indexWhere((e) => e.$2 && e.$1.provider == provider);
  if (i >= 0) return i;
  // A provider outside the list is never turned off.
  return kLyricSources.any((s) => s.provider == provider) ? null : lyricSources.value.length;
}
