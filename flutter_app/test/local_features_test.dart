import 'package:flutter_test/flutter_test.dart';
import 'package:waveform/client_album_resolver.dart' show ArtistAlbumSummary;
import 'package:waveform/desktop/feedback.dart';
import 'package:waveform/library_page.dart' show playlistAsText;
import 'package:waveform/new_releases.dart';
import 'package:waveform/smart_wave.dart' show isSongLength, spaceArtists;
import 'package:waveform/src/rust/api/core.dart' show Track;
import 'package:waveform/src/rust/api/library.dart' show PlaylistInfo;

Track _t(String id, String artist, {double sec = 200, String source = 'youtube'}) =>
    Track(source: source, id: id, title: 'T$id', artist: artist, durationSec: sec, url: '');

void main() {
  test('the wave keeps songs and does not repeat an artist side by side', () {
    expect(isSongLength(_t('1', 'A')), isTrue);
    expect(isSongLength(_t('1', 'A', sec: 20)), isFalse);
    expect(isSongLength(_t('1', 'A', sec: 3600)), isFalse);
    final spaced = spaceArtists([_t('1', 'A'), _t('2', 'A'), _t('3', 'B'), _t('4', 'C')]);
    expect(spaced.map((t) => t.id).toSet(), {'1', '2', '3', '4'});
    for (var i = 1; i < spaced.length; i++) {
      expect(spaced[i].artist, isNot(spaced[i - 1].artist));
    }
  });

  test('a playlist is shared as a list of songs', () {
    final text = playlistAsText(PlaylistInfo(id: 'p', name: 'Festa', tracks: [_t('1', 'A')]));
    expect(text, contains('Festa'));
    expect(text, contains('A'));
    expect(text, contains('T1'));
  });

  test('the feedback page opens with the version filled in', () {
    final uri = feedbackUri('0.15.2', 'Windows 11 & cia');
    expect(uri.host, 'github.com');
    expect(uri.queryParameters['body'], allOf(contains('0.15.2'), contains('Windows 11 & cia')));
  });

  test('only releases of the last days that were not seen yet are new', () {
    ArtistAlbumSummary a(String id, {int year = 2026}) => ArtistAlbumSummary(
        id: id, source: 'deezer', catalogId: id, title: id, artist: 'A', year: year);
    final now = DateTime(2026, 12, 24);
    final albums = [a('Velho', year: 2019), a('Visto'), a('Novo')];
    List<String> picked(Set<String>? seen) =>
        [for (final r in pickNewReleases(albums, seen, now)) r.title];
    expect(picked(null), isEmpty, reason: 'an artist just followed announces nothing');
    expect(picked({releaseKey(a('Visto'))}), ['Novo']);
    expect(isRecentRelease(a('x', year: 2025), DateTime(2026, 1, 5)), isTrue);
    expect(isRecentRelease(a('x', year: 2025), DateTime(2026, 6, 5)), isFalse);
  });
}
