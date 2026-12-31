import 'dart:convert';
import 'dart:typed_data';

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

  test('uses the video and its frame when there is one, and the square picture last', () {
    final video = parseAppleArtistPage(_page({
      'artistLogo': null,
      'wideArtwork': null,
      'wideVideoArtwork': {
        'dictionary': {
          'motionArtistFullscreen16x9': {'video': 'https://v.apple.com/full.m3u8'},
          'motionArtistWide16x9': {
            'video': 'https://v.apple.com/wide.m3u8',
            'previewFrame': _picture('frame')['dictionary'],
          },
        },
      },
      'artwork': _picture('square'),
    }))!;
    expect((video.logo, video.darkLogo), (null, false));
    expect(video.hero, contains('/frame/'));
    expect('${video.heroVideo}', 'https://v.apple.com/wide.m3u8');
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

  test('moving cover: the first album of that very song which has one', () async {
    final asked = <String>[];
    debugAppleArtHttp = MockClient((r) async {
      asked.add(r.url.path);
      return switch (r.url.path) {
        '/search' => http.Response(
            jsonEncode({
              'results': [
                {'artistName': 'Kids', 'trackName': 'Houdini', 'collectionName': 'Houdini', 'collectionId': 1},
                {'artistName': 'Dua Lipa', 'trackName': 'Houdini (Live)', 'collectionId': 2},
                {'artistName': 'Dua Lipa', 'trackName': 'Houdini', 'collectionName': 'Radical Optimism', 'collectionId': 3},
                {'artistName': 'Dua Lipa & X', 'trackName': 'Houdini (feat. X)', 'collectionName': 'Houdini - Single', 'collectionId': 4},
              ],
            }),
            200),
        '/us/album/3' => http.Response(_page({'videoArtwork': null}), 200),
        '/us/album/4' => http.Response(
            _page({
              'videoArtwork': {
                'dictionary': {
                  'motionDetailSquare': {'video': 'https://v.apple.com/a/all.m3u8'},
                },
              },
            }),
            200),
        '/a/all.m3u8' => http.Response(
            '#EXTM3U\n'
            '#EXT-X-STREAM-INF:AVERAGE-BANDWIDTH=9,BANDWIDTH=900000,CODECS="avc1.64001f",RESOLUTION=486x486\nsmall.m3u8\n'
            '#EXT-X-STREAM-INF:AVERAGE-BANDWIDTH=9,BANDWIDTH=3000000,CODECS="avc1.64001f",RESOLUTION=960x960\nb/good.m3u8\n'
            '#EXT-X-STREAM-INF:AVERAGE-BANDWIDTH=9,BANDWIDTH=2000000,CODECS="hvc1.2",RESOLUTION=960x960\nhevc.m3u8\n'
            '#EXT-X-STREAM-INF:AVERAGE-BANDWIDTH=9,BANDWIDTH=4000000,CODECS="avc1.64001f",RESOLUTION=960x960\nheavy.m3u8\n'
            '#EXT-X-STREAM-INF:AVERAGE-BANDWIDTH=9,BANDWIDTH=9000000,CODECS="avc1.64001f",RESOLUTION=1080x1080\nhuge.m3u8\n',
            200),
        '/a/b/good.m3u8' =>
          http.Response('#EXTM3U\n#EXT-X-MAP:URI="good.mp4",BYTERANGE="9@0"\n', 200),
        _ => http.Response('', 404),
      };
    });
    expect('${await appleAlbumMotion('Houdini', 'Dua Lipa', song: true)}', 'https://v.apple.com/a/b/good.mp4');
    expect(asked, ['/search', '/us/album/3', '/us/album/4', '/a/all.m3u8', '/a/b/good.m3u8']);
    expect(await appleAlbumMotion('Other', 'Dua Lipa', song: true), isNull);

    asked.clear();
    expect(await appleAlbumMotion('Houdini', 'Dua Lipa'), isNotNull); // the album of that name
    expect(asked, ['/search', '/us/album/4', '/a/all.m3u8', '/a/b/good.m3u8']);
  });

  test("a moving cover's clock is moved to zero", () {
    List<int> box(String kind, List<int> body) => [
          ...(ByteData(4)..setUint32(0, body.length + 8)).buffer.asUint8List(),
          ...kind.codeUnits,
          ...body,
        ];
    List<int> piece(int time) =>
        box('moof', [...box('mfhd', [1]), ...box('traf', box('tfdt', [0, 0, 0, 0, 0, 0, 0, time]))]);
    List<int> movie(int a, int b) =>
        [...box('ftyp', []), ...piece(a), ...box('mdat', 'tfdt'.codeUnits), ...piece(b)];

    final mp4 = Uint8List.fromList(movie(100, 180));
    startMotionAtZero(mp4);
    expect(mp4, movie(0, 80));
    startMotionAtZero(Uint8List.fromList([0, 0, 0, 1, 1])); // broken file: no harm
  });
}
