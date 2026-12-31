import 'package:flutter/material.dart';

import '../i18n.dart' show tr;
import '../src/rust/api/core.dart' show Track;
import 'desktop_theme_tokens.dart' show DesktopTokens;

/// A song row that can be dragged onto a playlist of the sidebar. With [onMoveHere], songs
/// dropped on it take its place in the list.
class TrackDrag extends StatelessWidget {
  const TrackDrag({super.key, required this.track, required this.child, this.onMoveHere});

  final Track track;
  final Widget child;
  final ValueChanged<Track>? onMoveHere;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final row = Draggable<Track>(
      data: track,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      // A finger scrolls the list up and down.
      affinity: Axis.horizontal,
      feedback: Transform.translate(
        offset: const Offset(12, 8),
        child: Material(
          color: DesktopTokens.menuSurface(context),
          elevation: 8,
          borderRadius: BorderRadius.circular(8),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 280),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Text(
                '${track.title} · ${track.artist}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: cs.onSurface),
              ),
            ),
          ),
        ),
      ),
      child: child,
    );
    final move = onMoveHere;
    if (move == null) return row;
    return DragTarget<Track>(
      onWillAcceptWithDetails: (d) => d.data.id != track.id,
      onAcceptWithDetails: (d) => move(d.data),
      builder: (context, over, _) => DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          border: over.isEmpty ? null : Border(top: BorderSide(color: cs.primary, width: 2)),
        ),
        child: Semantics(hint: tr('Arraste para mudar a ordem'), child: row),
      ),
    );
  }
}
