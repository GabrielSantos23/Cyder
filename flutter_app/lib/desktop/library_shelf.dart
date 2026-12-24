// The sidebar's pinned and recently opened playlists, albums and artists.
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../client_album_resolver.dart' show ArtistAlbumSummary;
import '../src/rust/api/core.dart' show Track;
import '../src/rust/api/library.dart' show getSetting, setSetting;

enum ShelfKind { playlist, album, artist }

/// Something the sidebar can open again.
@immutable
class ShelfItem {
  const ShelfItem._(this.kind, this.id, this.title, this.by, this.artwork, this._data);

  /// A playlist of the app itself; name and cover are read from it when shown.
  const ShelfItem.playlist(String id, String title)
      : this._(ShelfKind.playlist, id, title, '', null, const {});

  /// An album or playlist from a catalogue.
  ShelfItem.catalog(ArtistAlbumSummary a)
      : this._(ShelfKind.album, a.id, a.title, a.artist, a.artwork, {
          'source': a.source,
          'catalog_id': a.catalogId,
          'type': a.kind,
          'year': a.year,
        });

  /// The album a song belongs to.
  ShelfItem.albumOf(Track t, {required String title, required String artist, String? artwork})
      : this._(ShelfKind.album, 'of:${t.source}:${t.id}', title, artist, artwork ?? t.artwork, {
          'track': {
            'source': t.source,
            'id': t.id,
            'title': t.title,
            'artist': t.artist,
            'artwork': t.artwork,
            'duration': t.durationSec,
          },
        });

  ShelfItem.artist(String name, String? source, {String? artwork})
      : this._(ShelfKind.artist, 'artist:${name.toLowerCase()}', name, '', artwork, {'source': source});

  final ShelfKind kind;
  final String id;
  final String title;
  final String by;
  final String? artwork;
  final Map<String, dynamic> _data;

  String? get source => _data['source'] as String?;
  bool get isPlaylist => kind == ShelfKind.playlist || _data['type'] == 'playlist';

  /// Set for what [ShelfItem.catalog] made.
  ArtistAlbumSummary? get catalog => _data['catalog_id'] == null
      ? null
      : ArtistAlbumSummary(
          id: id,
          source: source ?? '',
          catalogId: _data['catalog_id'] as String,
          title: title,
          artist: by,
          artwork: artwork,
          year: _data['year'] as int?,
          kind: _data['type'] as String? ?? 'album',
        );

  /// Set for what [ShelfItem.albumOf] made.
  Track? get track {
    final t = _data['track'];
    if (t is! Map) return null;
    return Track(
      source: t['source'] as String,
      id: t['id'] as String,
      title: t['title'] as String,
      artist: t['artist'] as String,
      artwork: t['artwork'] as String?,
      durationSec: (t['duration'] as num).toDouble(),
      url: '',
    );
  }

  Map<String, dynamic> toJson() => {
        'kind': kind.name,
        'id': id,
        'title': title,
        'by': by,
        'artwork': artwork,
        'data': _data,
      };

  static ShelfItem fromJson(Map<String, dynamic> j) => ShelfItem._(
        ShelfKind.values.byName(j['kind'] as String),
        j['id'] as String,
        j['title'] as String,
        j['by'] as String,
        j['artwork'] as String?,
        (j['data'] as Map).cast<String, dynamic>(),
      );

  @override
  bool operator ==(Object other) => other is ShelfItem && other.kind == kind && other.id == id;

  @override
  int get hashCode => Object.hash(kind, id);
}

const int maxRecents = 12;

final ValueNotifier<List<ShelfItem>> pinnedShelf = ValueNotifier(const []);
final ValueNotifier<List<ShelfItem>> recentShelf = ValueNotifier(const []);

/// Titles of the sidebar sections the user closed.
final ValueNotifier<Set<String>> closedShelves = ValueNotifier(const {});

const _pinsKey = 'ui_desktop_pins';
const _recentsKey = 'ui_desktop_recents';
const _closedKey = 'ui_desktop_closed_sections';

Future<void> loadLibraryShelf() async {
  Future<void> read(String key, void Function(List<dynamic>) use) async {
    try {
      final raw = await getSetting(key: key);
      if (raw != null && raw.isNotEmpty) use(jsonDecode(raw) as List);
    } catch (e) {
      debugPrint('$key: $e');
    }
  }

  List<ShelfItem> items(List<dynamic> l) =>
      [for (final e in l) ShelfItem.fromJson((e as Map).cast<String, dynamic>())];
  await read(_pinsKey, (l) => pinnedShelf.value = items(l));
  await read(_recentsKey, (l) => recentShelf.value = items(l));
  await read(_closedKey, (l) => closedShelves.value = l.cast<String>().toSet());
}

Future<void> _save(String key, Object value) async {
  try {
    await setSetting(key: key, value: jsonEncode(value));
  } catch (e) {
    debugPrint('$key: $e');
  }
}

void togglePinned(ShelfItem item) {
  final now = pinnedShelf.value;
  pinnedShelf.value =
      now.contains(item) ? [for (final i in now) if (i != item) i] : [...now, item];
  _save(_pinsKey, pinnedShelf.value);
}

/// Puts [item] first among the recent ones.
void noteRecent(ShelfItem item) {
  if (recentShelf.value.firstOrNull == item) return;
  recentShelf.value =
      [item, for (final i in recentShelf.value) if (i != item) i].take(maxRecents).toList();
  _save(_recentsKey, recentShelf.value);
}

void toggleShelfClosed(String section) {
  final now = closedShelves.value;
  closedShelves.value = now.contains(section) ? ({...now}..remove(section)) : {...now, section};
  _save(_closedKey, closedShelves.value.toList());
}

const _accents = {
  'á': 'a', 'à': 'a', 'â': 'a', 'ã': 'a', 'ä': 'a', 'é': 'e', 'ê': 'e', 'è': 'e', 'ë': 'e', //
  'í': 'i', 'ï': 'i', 'ó': 'o', 'ô': 'o', 'õ': 'o', 'ö': 'o', 'ú': 'u', 'ü': 'u', 'ç': 'c', 'ñ': 'n',
};

/// Whether [name] holds what was typed, ignoring case and accents.
bool shelfMatches(String name, String typed) {
  String plain(String s) => s.toLowerCase().split('').map((c) => _accents[c] ?? c).join();
  return plain(name).contains(plain(typed.trim()));
}
