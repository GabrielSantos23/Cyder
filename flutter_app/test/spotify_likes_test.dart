import 'package:flutter_test/flutter_test.dart';
import 'package:waveform/smart_wave.dart';
import 'package:waveform/spotify_mode.dart';
import 'package:waveform/src/rust/api/core.dart' show Track;
import 'package:waveform/src/rust/frb_generated.dart';

Track _track(String source, String id) =>
    Track(source: source, id: id, title: id, artist: 'A', durationSec: 1, url: '');

class _Core implements RustLibApi {
  final app = <String>{};
  final sent = <String>[];
  bool offline = false;

  @override
  dynamic noSuchMethod(Invocation i) {
    final a = i.namedArguments;
    List<String> keys() => [for (final t in a[#tracks] as List<Track>) '${t.source}:${t.id}'];
    switch (i.memberName) {
      case #crateApiLibraryIsFavorite:
        return Future.value(app.contains('${a[#source]}:${a[#id]}'));
      case #crateApiLibraryLikeTracks:
        app.addAll(keys());
        return Future<void>.value();
      case #crateApiLibraryUnlikeTracks:
        app.removeAll(keys());
        return Future<void>.value();
      case #crateApiSpotifySpotifyMatch:
        return Future<String?>.value(a[#id] == 'unknown' ? null : 'sp-${a[#id]}');
      case #crateApiSpotifySpotifySetLiked:
        if (offline) return Future<void>.error('offline');
        sent.add('${a[#liked]} ${(a[#ids] as List<String>).join(',')}');
        return Future<void>.value();
    }
    return super.noSuchMethod(i);
  }
}

void main() {
  final core = _Core();
  setUpAll(() => RustLib.initMock(api: core));
  setUp(() {
    core.app.clear();
    core.sent.clear();
    core.offline = false;
    spotifyActive.value = true;
    spotifyLikes = {'spotify:old'};
  });
  tearDown(() {
    spotifyActive.value = false;
    spotifyLikes = {};
  });

  test('likes go to the account, by their Spotify version', () async {
    final all = [_track('spotify', 'a'), _track('youtube', 'b'), _track('youtube', 'unknown'), _track('local', 'c')];
    await setTracksLiked(all, true);
    expect(core.sent, ['true a,sp-b']);
    expect(spotifyLikes, {'spotify:old', 'spotify:a', 'spotify:sp-b'});
    expect(core.app, {'spotify:a', 'youtube:b', 'youtube:unknown', 'local:c'});

    await setTracksLiked([_track('spotify', 'old')], false);
    expect(core.sent.last, 'false old');
    expect(await isTrackLiked(_track('spotify', 'old')), isFalse);
  });

  test('a failure on Spotify changes nothing', () async {
    core.offline = true;
    await expectLater(setTracksLiked([_track('spotify', 'a')], true), throwsA('offline'));
    expect(core.app, isEmpty);
    expect(spotifyLikes, {'spotify:old'});
  });

  test('with the mode off only the app changes', () async {
    spotifyActive.value = false;
    await setTracksLiked([_track('spotify', 'a')], true);
    expect(core.sent, isEmpty);
    expect(core.app, {'spotify:a'});
  });
}
