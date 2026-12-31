import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waveform/artist_names.dart';

void main() {
  test('splits the artists of a song, but not names with a comma', () {
    expect(splitArtists('Queen, David Bowie'), ['Queen', 'David Bowie']);
    expect(splitArtists('Tyler, The Creator, The Weeknd'), ['Tyler, The Creator', 'The Weeknd']);
    expect(splitArtists('Earth, Wind & Fire'), ['Earth, Wind & Fire']);
    expect(splitArtists('Djavan'), ['Djavan']);
    expect(splitArtists(' '), isEmpty);
  });

  testWidgets('each name opens its own artist', (tester) async {
    final opened = <String>[];
    Widget line(List<String> names) => MaterialApp(
          home: Center(
            child: ArtistNames(names: names, onTap: opened.add, style: const TextStyle(fontSize: 20)),
          ),
        );
    await tester.pumpWidget(line(['Queen', 'David Bowie']));
    final text = find.text('Queen, David Bowie');
    await tester.tapAt(tester.getTopLeft(text) + const Offset(8, 10));
    await tester.tapAt(tester.getTopRight(text) + const Offset(-8, 10));
    // The row now shows another song.
    await tester.pumpWidget(line(['Djavan']));
    await tester.tap(find.text('Djavan'));
    expect(opened, ['Queen', 'David Bowie', 'Djavan']);
  });
}
