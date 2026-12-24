// Order and custom appearance of tiles in Biblioteca → Playlists:
// drag to move, pin to keep a tile in its place, customize «Curtidas» icon/palette/photo,
// and set custom gallery covers on playlists.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'src/rust/api/library.dart';

/// Tile id of «Curtidas» (playlists have their own ids).
const favTileId = '__fav__';

class TileOrder {
  TileOrder._();
  static final instance = TileOrder._();

  static const validFavIcons = <String>[
    'favorite',
    'local_fire_department',
    'star',
    'auto_awesome',
    'bolt',
    'headphones',
    'album',
    'diamond',
  ];

  static const validFavStyles = <String>[
    'accent',
    'violet',
    'indigo',
    'ocean',
    'teal',
    'emerald',
    'lime',
    'amber',
    'sunset',
    'crimson',
    'rose',
    'obsidian',
  ];

  static final RegExp _hexStyleRe = RegExp(r'^#[0-9a-fA-F]{6}$');

  static bool isValidFavStyle(String? s) =>
      s != null && (validFavStyles.contains(s) || _hexStyleRe.hasMatch(s));

  static String normalizeFavStyle(String? s) {
    if (s == null) return 'accent';
    if (validFavStyles.contains(s)) return s;
    if (_hexStyleRe.hasMatch(s)) return s.toLowerCase();
    return 'accent';
  }

  List<String> order = [];
  Set<String> pinned = {};
  Map<String, int> counts = {};
  String favIcon = 'favorite';
  String favStyle = 'accent';
  String? favCover;
  Map<String, String> covers = {};
  String view = 'grid';
  bool _loaded = false;

  bool get isListView => view == 'list';

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      order = List<String>.from(jsonDecode(await getSetting(key: 'tiles_order') ?? '[]') as List);
      pinned = Set<String>.from(jsonDecode(await getSetting(key: 'tiles_pinned') ?? '[]') as List);
      counts = Map<String, int>.from(jsonDecode(await getSetting(key: 'tiles_counts') ?? '{}') as Map);
    } catch (_) {}
    try {
      final rawFav = await getSetting(key: 'tiles_fav');
      if (rawFav != null && rawFav.isNotEmpty) {
        final m = jsonDecode(rawFav) as Map<String, dynamic>;
        final ic = m['icon'] as String?;
        final st = m['style'] as String?;
        final cv = m['cover'] as String?;
        if (ic != null && validFavIcons.contains(ic)) favIcon = ic;
        if (isValidFavStyle(st)) favStyle = normalizeFavStyle(st);
        favCover = (cv != null && cv.isNotEmpty) ? cv : null;
      }
    } catch (_) {}
    try {
      final rawCovers = await getSetting(key: 'tiles_covers');
      if (rawCovers != null && rawCovers.isNotEmpty) {
        final m = jsonDecode(rawCovers) as Map<String, dynamic>;
        covers = {
          for (final e in m.entries)
            if (e.value is String && (e.value as String).isNotEmpty) e.key: e.value as String,
        };
      }
    } catch (_) {}
    try {
      if (await getSetting(key: 'tiles_view') == 'list') view = 'list';
    } catch (_) {}
  }

  Future<void> save() async {
    await setSetting(key: 'tiles_order', value: jsonEncode(order));
    await setSetting(key: 'tiles_pinned', value: jsonEncode(pinned.toList()));
    await setSetting(key: 'tiles_counts', value: jsonEncode(counts));
    await setSetting(
      key: 'tiles_fav',
      value: jsonEncode({'icon': favIcon, 'style': favStyle, 'cover': favCover ?? ''}),
    );
    await setSetting(key: 'tiles_covers', value: jsonEncode(covers));
    await setSetting(key: 'tiles_view', value: view);
  }

  /// [now]: tile id → track count, in the engine's order. Returns the tile order to show.
  List<String> arrange(Map<String, int> now) {
    var orderOrPinChanged = false;
    var countsChanged = false;
    final next = order.where(now.containsKey).toList();
    if (next.length != order.length) orderOrPinChanged = true;
    final known = next.toSet();
    // New tiles, and unpinned ones that just got tracks, go to the front of the unpinned.
    final bump = <String>[
      for (final id in now.keys)
        if (!known.contains(id) || (!pinned.contains(id) && now[id]! > (counts[id] ?? now[id]!))) id,
    ];
    if (bump.isNotEmpty) {
      orderOrPinChanged = true;
      next.removeWhere(bump.contains);
      // Pinned tiles keep their indices, the unpinned fill the free slots in order.
      final pinnedAt = <int, String>{for (var i = 0; i < next.length; i++) if (pinned.contains(next[i])) i: next[i]};
      final loose = [...bump, ...next.where((id) => !pinned.contains(id))];
      final total = next.length + bump.length;
      next
        ..clear()
        ..addAll([for (var i = 0, j = 0; i < total; i++) pinnedAt[i] ?? loose[j++]]);
    }
    if (!_sameCounts(now)) countsChanged = true;
    counts = Map.of(now);
    order = next;
    final beforePinLen = pinned.length;
    pinned.removeWhere((id) => !now.containsKey(id));
    if (pinned.length != beforePinLen) orderOrPinChanged = true;
    if (orderOrPinChanged) {
      unawaited(save());
    } else if (countsChanged) {
      unawaited(setSetting(key: 'tiles_counts', value: jsonEncode(counts)));
    }
    return order;
  }

  bool _sameCounts(Map<String, int> now) =>
      now.length == counts.length && now.entries.every((e) => counts[e.key] == e.value);

  bool isPinned(String id) => pinned.contains(id);

  Future<void> togglePin(String id) async {
    await load();
    if (!pinned.remove(id)) pinned.add(id);
    await save();
  }

  String? playlistCover(String id) {
    final u = covers[id];
    return (u != null && u.isNotEmpty) ? u : null;
  }

  Future<void> setPlaylistCover(String id, String? url) async {
    await load();
    if (url == null || url.isEmpty) {
      covers.remove(id);
    } else {
      covers[id] = url;
    }
    await save();
  }

  Future<void> setFavVisual({String? icon, String? style, String? cover, bool clearCover = false}) async {
    await load();
    if (icon != null && validFavIcons.contains(icon)) favIcon = icon;
    if (style != null && isValidFavStyle(style)) favStyle = normalizeFavStyle(style);
    if (clearCover) {
      favCover = null;
    } else if (cover != null) {
      favCover = cover.isEmpty ? null : cover;
    }
    await save();
  }

  Future<void> resetFavVisual() async {
    await load();
    favIcon = 'favorite';
    favStyle = 'accent';
    favCover = null;
    await save();
  }

  Future<void> removeTile(String id) async {
    await load();
    order.remove(id);
    pinned.remove(id);
    counts.remove(id);
    covers.remove(id);
    await save();
  }

  Future<void> setView(String next) async {
    await load();
    final norm = next == 'list' ? 'list' : 'grid';
    if (view == norm) return;
    view = norm;
    await save();
  }

  Future<void> toggleView() async {
    await load();
    await setView(isListView ? 'grid' : 'list');
  }

  @visibleForTesting
  void resetForTest() {
    order = [];
    pinned = {};
    counts = {};
    favIcon = 'favorite';
    favStyle = 'accent';
    favCover = null;
    covers = {};
    view = 'grid';
    _loaded = false;
  }
}
