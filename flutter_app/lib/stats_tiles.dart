// Profile → «Estatísticas»: tiles on a 2-column grid, each tile has its own look in
// each size (1×1, 2×1, 2×2). In the profile's «Editar» mode a tile is dragged to
// move it and tapped to change its size. The layout is saved by the caller (own
// profile) and published with the profile, so visitors see the same arrangement.



/// Tile sizes: small 1×1, wide 2×1, large 2×2.
enum TileSize { s, w, l }

/// Order + size of every tile, as stored / published (`{"order": [...], "sizes": {...}}`).
class StatsLayout {
  const StatsLayout(this.order, this.sizes);
  final List<String> order;
  final Map<String, TileSize> sizes;

  static const ids = ['listened', 'top', 'dayparts', 'week', 'library'];
  static const defaults = {
    'listened': TileSize.l,
    'top': TileSize.s,
    'dayparts': TileSize.s,
    'week': TileSize.w,
    'library': TileSize.w,
  };
  static const initial = StatsLayout(ids, defaults);

  TileSize sizeOf(String id) => sizes[id] ?? defaults[id] ?? TileSize.s;

  /// Every known tile exactly once, in the saved order (new tiles at the end).
  List<String> get fullOrder => [...order.where(ids.contains), ...ids.where((id) => !order.contains(id))];

  Map<String, dynamic> toJson() => {
        'order': fullOrder,
        'sizes': {for (final id in ids) id: sizeOf(id).name},
      };

  factory StatsLayout.fromJson(Object? j) {
    if (j is! Map) return initial;
    final order = [for (final x in (j['order'] as List? ?? const [])) if (x is String && ids.contains(x)) x];
    final sizes = <String, TileSize>{};
    final raw = j['sizes'];
    if (raw is Map) {
      for (final e in raw.entries) {
        final s = TileSize.values.where((v) => v.name == e.value).firstOrNull;
        if (s != null && e.key is String) sizes[e.key as String] = s;
      }
    }
    return StatsLayout(order.isEmpty ? ids : order, {...defaults, ...sizes});
  }
}

// baseline row height (412dp @ 1.0x)
// ───────────────────────── artist avatars

/// Finds an artist's picture by name (set by the app; tests leave it null → letters).
Future<String?> Function(String name)? artistAvatarLookup;

// ───────────────────────── the record

