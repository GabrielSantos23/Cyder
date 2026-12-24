import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:waveform/apple_artist_art.dart';

String _page(Map<String, dynamic> header) =>
    '<html><script type="application/json" id="serialized-server-data">${jsonEncode({
      'data': [
        {
          'data': {
            'sections': [
              {
                'items': [header],
              },
            ],
          },
        },
      ],
    })}</script></html>';

Map<String, dynamic> _picture(String id, [String color = 'ffffff']) => {
      'dictionary': {'url': 'https://is1-ssl.mzstatic.com/$id/{w}x{h}{c}.{f}', 'bgColor': color},
    };

void main() {
  tearDown(() => debugAppleArtHttp = null);

  test('reads the wide picture and the wordmark', () {
    final art = parseAppleArtistPage(_page({
      'artistLogo': _picture('logo', '0a0b0b'),
      'wideArtwork': _picture('wide', '1f2616'),
      'artwork': _picture('square'),
    }))!;
    expect(art.logo, 'https://is1-ssl.mzstatic.com/logo/1000x1000bb.png');
    expect(art.darkLogo, isTrue);
    expect(art.hero, 'https://is1-ssl.mzstatic.com/wide/2400x2400bb.jpg');
    expect(art.heroColor, 0x1f2616);
  });

  test('without them, uses the frame of the video, then the square picture', () {
    final video = parseAppleArtistPage(_page({
      'artistLogo': null,
      'wideArtwork': null,
      'wideVideoArtwork': {
        'dictionary': {
          'motionArtistWide16x9': {'previewFrame': _picture('frame')['dictionary']},
        },
      },
      'artwork': _picture('square'),
    }))!;
    expect((video.logo, video.darkLogo), (null, false));
    expect(video.hero, contains('/frame/'));
    expect(parseAppleArtistPage(_page({'artwork': _picture('square')}))!.hero, contains('/square/'));
    expect(parseAppleArtistPage('<html></html>'), isNull);
  });

  test('takes only the artist with that name; a failure is tried again', () async {
    final asked = <String>[];
    debugAppleArtHttp = MockClient((r) async {
      asked.add(r.url.path);
      if (r.url.host == 'music.apple.com') {
        return http.Response(_page({'artistLogo': _picture('jay')}), 200);
      }
      return http.Response.bytes(
        utf8.encode(jsonEncode({
          'results': [
            {'artistName': 'Jay', 'artistId': 1},
            {'artistName': 'JAŸ-Z', 'artistId': 2},
          ],
        })),
        200,
      );
    });
    expect((await appleArtistArt('Jay-Z'))!.logo, contains('/jay/'));
    expect(asked, ['/search', '/us/artist/2']);
    expect(await appleArtistArt('Nobody'), isNull);

    debugAppleArtHttp = MockClient((_) async => http.Response('', 500));
    expect(await appleArtistArt('Jay'), isNull);
    debugAppleArtHttp = MockClient((r) async => r.url.host == 'music.apple.com'
        ? http.Response(_page({'artistLogo': _picture('later')}), 200)
        : http.Response('{"results":[{"artistName":"Jay","artistId":1}]}', 200));
    expect((await appleArtistArt('Jay'))!.logo, contains('/later/'));
  });
}
