import 'package:flutter/gestures.dart' show TapGestureRecognizer;
import 'package:flutter/material.dart';

import 'src/rust/api/core.dart' show Track;

// shortcut: a list of the known names with commas, carry each artist apart in Track if more show up.
final _withComma = RegExp(
  'Tyler, The Creator|Earth, Wind & Fire|Crosby, Stills(?:, Nash & Young| & Nash)|'
  'Emerson, Lake & Palmer|Blood, Sweat & Tears|Peter, Paul (?:and|&) Mary|'
  'Dave Dee, Dozy, Beaky, Mick & Tich|Now, Now',
  caseSensitive: false,
);

/// The artists of a line like "Queen, David Bowie".
List<String> splitArtists(String artists) => {
      for (final name in artists
          .replaceAllMapped(_withComma, (m) => m[0]!.replaceAll(', ', '\u0000'))
          .split(', '))
        if (name.trim().isNotEmpty) name.trim().replaceAll('\u0000', ', '),
    }.toList();

/// The artists of [t]. On SoundCloud the name is one account, commas or not.
List<String> artistsOf(Track t) =>
    t.source == 'soundcloud' ? [t.artist.trim()] : splitArtists(t.artist);

/// A track's artists on one line, each a link of its own.
class ArtistNames extends StatefulWidget {
  const ArtistNames({
    super.key,
    required this.names,
    required this.onTap,
    required this.style,
    this.hoverColor,
  });

  final List<String> names;
  final ValueChanged<String> onTap;
  final TextStyle style;
  final Color? hoverColor;

  @override
  State<ArtistNames> createState() => _ArtistNamesState();
}

class _ArtistNamesState extends State<ArtistNames> {
  final List<TapGestureRecognizer> _taps = [];
  int? _hovered;

  @override
  void dispose() {
    for (final t in _taps) {
      t.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final names = widget.names;
    while (_taps.length < names.length) {
      final i = _taps.length;
      _taps.add(TapGestureRecognizer()..onTap = () => widget.onTap(widget.names[i]));
    }
    final hover = widget.hoverColor ?? Theme.of(context).colorScheme.onSurface;
    return Text.rich(
      TextSpan(
        children: [
          for (final (i, name) in names.indexed) ...[
            if (i > 0) const TextSpan(text: ', '),
            TextSpan(
              text: name,
              recognizer: _taps[i],
              mouseCursor: SystemMouseCursors.click,
              onEnter: (_) => setState(() => _hovered = i),
              onExit: (_) => setState(() => _hovered = null),
              style: _hovered == i
                  ? TextStyle(
                      color: hover,
                      decoration: TextDecoration.underline,
                      decorationColor: hover,
                    )
                  : null,
            ),
          ],
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: widget.style,
    );
  }
}
