// The per-year archive of what was listened to, for the Year in Review.
import 'dart:convert';

import 'src/rust/api/core.dart' show Track;
import 'src/rust/api/library.dart' show getSetting, setSetting;

const String listenLogSettingKey = 'listen_log_v1';
const String yearStatsSettingKey = 'year_stats_v1';

const int _maxYearTracks = 60;
const int _maxYearArtists = 40;

String _isoDay(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// Records a counted listen into the compact per-year archive (`year_stats_v1`)
/// so Year in Review accumulates exact top tracks, active days, and months.
Future<void> recordYearListen(Track t, {DateTime? at}) async {
  if (!const {'soundcloud', 'youtube', 'bandcamp', 'spotify'}.contains(t.source)) return;
  final now = at ?? DateTime.now();
  final yKey = '${now.year}';
  final root = await _readJsonMap(yearStatsSettingKey);
  final y = _readYearEntry(root[yKey]);

  final dur = t.durationSec > 0 ? t.durationSec : 180.0;
  y['plays'] = ((y['plays'] as num?)?.toInt() ?? 0) + 1;
  y['sec'] = ((y['sec'] as num?)?.toDouble() ?? 0.0) + dur;

  final days = <String>{
    for (final d in (y['days'] as List? ?? const []))
      if (d is String && d.isNotEmpty) d,
    _isoDay(now),
  }.toList()
    ..sort();
  y['days'] = days;

  final months = Map<String, dynamic>.from(y['months'] as Map? ?? const {});
  final mKey = '${now.month}';
  months[mKey] = ((months[mKey] as num?)?.toInt() ?? 0) + 1;
  y['months'] = months;

  final artist = t.artist.trim();
  if (artist.isNotEmpty) {
    final artists = Map<String, dynamic>.from(y['artists'] as Map? ?? const {});
    artists[artist] = ((artists[artist] as num?)?.toInt() ?? 0) + 1;
    y['artists'] = _trimTopMap(artists, _maxYearArtists);
  }

  final tracks = Map<String, dynamic>.from(y['tracks'] as Map? ?? const {});
  final tk = '${t.source}:${t.id}';
  final prev = tracks[tk] is Map ? Map<String, dynamic>.from(tracks[tk] as Map) : <String, dynamic>{};
  tracks[tk] = {
    's': t.source,
    'i': t.id,
    't': t.title,
    'a': t.artist,
    if (t.artwork != null && t.artwork!.isNotEmpty) 'w': t.artwork,
    'd': dur,
    'n': ((prev['n'] as num?)?.toInt() ?? 0) + 1,
  };
  y['tracks'] = _trimTopTrackMap(tracks, _maxYearTracks);

  root[yKey] = y;
  await setSetting(key: yearStatsSettingKey, value: jsonEncode(root));
}

Future<Map<String, dynamic>> readYearStatsArchive() =>
    _readJsonMap(yearStatsSettingKey);

Future<Map<String, dynamic>> _readJsonMap(String key) async {
  try {
    final raw = await getSetting(key: key);
    if (raw == null || raw.isEmpty) return <String, dynamic>{};
    final decoded = jsonDecode(raw);
    if (decoded is Map) return Map<String, dynamic>.from(decoded);
  } catch (_) {}
  return <String, dynamic>{};
}

Map<String, dynamic> _readYearEntry(Object? raw) {
  if (raw is Map) return Map<String, dynamic>.from(raw);
  return <String, dynamic>{};
}

Map<String, dynamic> _trimTopMap(Map<String, dynamic> m, int limit) {
  if (m.length <= limit) return m;
  final entries = m.entries.toList()
    ..sort((a, b) => ((b.value as num?)?.toInt() ?? 0).compareTo((a.value as num?)?.toInt() ?? 0));
  return {for (final e in entries.take(limit)) e.key: e.value};
}

Map<String, dynamic> _trimTopTrackMap(Map<String, dynamic> m, int limit) {
  if (m.length <= limit) return m;
  final entries = m.entries.toList()
    ..sort((a, b) {
      final an = (a.value is Map ? ((a.value as Map)['n'] as num?)?.toInt() : 0) ?? 0;
      final bn = (b.value is Map ? ((b.value as Map)['n'] as num?)?.toInt() : 0) ?? 0;
      return bn.compareTo(an);
    });
  return {for (final e in entries.take(limit)) e.key: e.value};
}

