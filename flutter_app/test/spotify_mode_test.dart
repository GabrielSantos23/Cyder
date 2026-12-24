import 'package:flutter_test/flutter_test.dart';
import 'package:waveform/client_album_resolver.dart' show spotifyAlbumData;
import 'package:waveform/search_source_preset.dart';
import 'package:waveform/spotify_mode.dart';
import 'package:waveform/src/rust/api/core.dart' show Track;
import 'package:waveform/src/rust/api/spotify.dart';

Track _track(String id, String title) => Track(
      source: 'spotify',
      id: id,
      title: title,
      artist: 'A',
      durationSec: 1,
      url: '',
    );

void main() {
  tearDown(() {
    spotifyActive.value = false;
    resetSearchSourcePresetForTest();
  });

  test('every search goes to Spotify only while the mode is on', () async {
    final asked = <String>[];
    debugLocalSearchInOverride = ({required query, required source}) async {
      asked.add(source);
      return [_track('1', 'x')];
    };
    debugIsSignedInOverride = () => false;
    Future<void> searchAll() async {
      for (final source in ['all', 'youtube', 'custom']) {
        await searchWithSelectedSource(query: 'q', source: source);
      }
    }

    await searchAll();
    expect(asked, ['all', 'youtube', 'soundcloud', 'youtube', 'spotify']);
    expect(normalizeArtistSource('youtube'), 'youtube');

    asked.clear();
    spotifyActive.value = true;
    await searchAll();
    expect(asked, ['spotify', 'spotify', 'spotify']);
    expect(normalizeArtistSource('youtube'), 'spotify');
    expect(artistSearchOrderForSource('soundcloud'), ['spotify']);
    expect(resolveQuickSearchSources('all', includeSpotify: false), ['spotify']);
  });

  test('the time zone sent to Spotify has the inverted Etc sign', () {
    expect(etcTimeZone(const Duration(hours: -3)), 'Etc/GMT+3');
    expect(etcTimeZone(const Duration(hours: 5, minutes: 30)), 'Etc/GMT-5');
    expect(etcTimeZone(Duration.zero), 'Etc/GMT');
  });

  test('a playlist owner is not shown as an artist; an album finds its seed', () {
    SpotifyCollection of(String kind) => SpotifyCollection(
          item: SpotifyItem(id: 'i', kind: kind, name: 'N', by: 'Owner'),
          tracks: [_track('1', 'One'), _track('2', 'Two')],
        );
    expect(spotifyAlbumData(of('playlist')).artist, '');
    final album = spotifyAlbumData(of('album'), seed: _track('2', 'Two'));
    expect((album.artist, album.seedIndex), ('Owner', 1));
  });
}
