import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:waveform/client_lyrics_resolver.dart';
import 'package:waveform/desktop/karaoke_text.dart';
import 'package:waveform/lyric_hit.dart';
import 'package:waveform/src/rust/api/core.dart' show Track;
import 'package:waveform/word_lyrics.dart';

const _ttml = '''
<tt><head><metadata><ttm:agent xml:id="v1"/></metadata></head><body><div begin="8.9">
<p begin="8.938" end="9.806" ttm:agent="v1"><span begin="8.938" end="9.472">Yeah,</span> <span begin="9.472" end="9.806">yeah</span></p>
<p begin="9.806" end="11.014" ttm:agent="v2"><span begin="9.806" end="11.014">Deko</span></p>
<p begin="13.091" ttm:agent="v1"><span begin="13.091" end="13.286">Walk</span> <span begin="13.286" end="13.481">it</span> <span ttm:role="x-bg"><span begin="14.260" end="14.454">(Walk</span> <span begin="14.454" end="14.649">it)</span></span></p>
<p begin="1:00.000" ttm:agent="v1"><span begin="60.0" end="60.1">H</span><span begin="60.1" end="60.5">ey</span><span ttm:role="x-translation">Oi</span></p>
<p begin="00:01:10.5">Linha &amp; sem palavras</p>
</div></body></tt>''';

void main() {
  test('reads words, syllables, backing vocals and voices from TTML', () {
    final lines = parseTtml(_ttml);
    expect(lines.map((l) => l.text), ['Yeah, yeah', 'Deko', 'Walk it', 'Hey', 'Linha & sem palavras']);
    expect(lines.map((l) => l.right), [false, true, false, false, false]);
    expect(lines[0].words.first.text, 'Yeah, ');
    expect(lines[0].words.first.end, 9.472);
    expect(lines[2].adlib.map((w) => w.text).join(), 'Walk it');
    expect(lines[2].endSec, 14.649);
    expect(lines[3].words.map((w) => w.text), ['H', 'ey']);
    expect(lines[4].timeSec, 70.5);
    expect(lines[4].words, isEmpty);
    const bg = '<span ttm:role="x-bg"><span begin="1" end="2">(What?)</span></span>';
    final split = parseTtml('<p begin="1">$bg<span begin="1" end="2">oi</span> $bg</p>');
    expect(split.single.adlib.map((w) => w.text).join(), 'What? What?');
    final inside = parseTtml('<p begin="1"><span begin="1" end="2">a</span><span begin="2" end="3"> b</span></p>');
    expect(inside.single.text, 'a b');
    expect(parseTtml('<p>a <span>b</span></p>'), isEmpty);
    expect(ttmlPlain('<p>a <span>b</span></p><p>c</p>'), 'a b\nc');
  });

  test('word times survive the cache and scaling', () {
    final line = parseTtml(_ttml)[2];
    final back = lyricLineFromJson(jsonDecode(jsonEncode(lyricLineToJson(line))) as Map) as WordLine;
    expect(back.words[1].start, 13.286);
    expect(back.adlib.length, 2);
    expect(back.scaled(2).words[1].start, closeTo(26.572, 1e-9));
    // Two voices at once stay two lines.
    expect(mergeNearbyLyricsLines([line, back]).length, 2);
  });

  test('BiniLyrics by syllable wins over LRCLIB; another length is refused', () async {
    debugDisableClientLyricsDiskCache = true;
    addTearDown(() {
      debugClientLyricsHttp = null;
      debugDisableClientLyricsDiskCache = false;
      clearClientLyricsResolverState();
    });
    debugClientLyricsHttp = MockClient((req) async {
      if (req.url.host == 'lyrics-api.binimum.org') {
        return http.Response(
          jsonEncode({
            'results': [
              {'track_name': 'Song', 'artist_name': 'Band', 'duration': 80, 'timing_type': 'word', 'lyricsUrl': 'https://x.test/a.ttml'},
            ],
          }),
          200,
        );
      }
      if (req.url.host == 'x.test') return http.Response(_ttml, 200);
      if (req.url.host == 'lrclib.net' && req.url.path == '/api/get') {
        return http.Response(
          jsonEncode({'id': 1, 'trackName': 'Song', 'artistName': 'Band', 'duration': 80, 'syncedLyrics': '[00:08.90]Yeah\n[00:09.80]Deko'}),
          200,
        );
      }
      return http.Response('', 404);
    });
    Track song(double sec) =>
        Track(source: 'spotify', id: 's$sec', title: 'Song', artist: 'Band', durationSec: sec, url: '');
    final hit = await resolveLyricsLocally(song(80.4));
    expect(hit!.$2, 'BiniLyrics');
    expect(hasWordTiming(hit.$1.synced), isTrue);
    expect((await resolveLyricsLocally(song(84)))!.$2, 'LRCLIB');
  });

  testWidgets('karaoke line paints through a word that wraps, then rests on pause', (tester) async {
    final playing = StreamController<bool>.broadcast();
    var now = 1.0;
    await tester.pumpWidget(MaterialApp(
      home: SizedBox(
        width: 90,
        child: KaraokeText(
          text: 'uma palavracomprida',
          lineStart: 1,
          active: true,
          words: const [LyricWord(1, 2, 'uma '), LyricWord(2, 3, 'palavracomprida')],
          style: const TextStyle(fontSize: 20, color: Colors.white),
          dim: Colors.grey,
          position: () => now,
          playing: () => true,
          playingChanges: playing.stream,
          seeks: null,
        ),
      ),
    ));
    for (now = 1.0; now < 3.5; now += 0.25) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(tester.takeException(), isNull);
    expect(tester.hasRunningAnimations, isTrue);
    playing.add(false);
    await tester.pump();
    await tester.pump();
    expect(tester.hasRunningAnimations, isFalse);
    unawaited(playing.close());
  });
}
