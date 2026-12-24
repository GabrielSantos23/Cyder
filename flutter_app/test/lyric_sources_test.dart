import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:waveform/client_lyrics_resolver.dart';
import 'package:waveform/desktop/desktop_settings_view.dart';
import 'package:waveform/lyric_sources.dart';
import 'package:waveform/poly_settings_controls.dart';
import 'package:waveform/src/rust/api/core.dart' show Track;
import 'package:waveform/word_lyrics.dart';

const _qrc = '<Lyric_1 LyricType="1" LyricContent="[ti:Song]\n[0,670]Song(0,60) (60,60)-(120,60) (180,60)Band(240,60)\n'
    '[671,955]Yo (671,187)&quot;pi(858,127)erre&quot;(985,125)\n[1700,200]作词(1700,100)：X(1800,100)\n'
    '[5937,2654]opp (opp)(5937,161)"/>';

void main() {
  final defaults = [for (final s in kLyricSources) (s, s.onByDefault)];
  tearDown(() {
    lyricSources.value = [for (final s in kLyricSources) (s, s.onByDefault)];
    debugClientLyricsHttp = null;
    debugDisableClientLyricsDiskCache = false;
    clearClientLyricsResolverState();
  });

  test('reads the word times of QRC, YRC and LRC', () {
    final qrc = parseQrc(_qrc, title: 'Song', artist: 'Band');
    expect(qrc.map((l) => l.text), ['Yo "pierre"', 'opp (opp)']);
    expect(qrc.first.words.map((w) => w.text), ['Yo ', '"pi', 'erre"']);
    expect(qrc.first.words[1].start, 0.858);
    expect(qrc.first.words[1].end, closeTo(0.985, 1e-9));

    final yrc = parseYrc('{"t":0}\n[1000,900](1000,300,0)Oi (1300,200,0)(eu)(1500,400,0) sou');
    expect(yrc.single.words.map((w) => w.text), ['Oi ', '(eu) ', 'sou']);
    expect(yrc.single.timeSec, 1.0);

    final lrc = parseWordLrc('[00:01.00]<00:01.00>a <00:01.50>b<00:01.80>[bg:<00:02.00>c]\n[00:03.00]d');
    expect(lrc.map((l) => l.text), ['a b', 'd']);
    expect(lrc.first.words.last.end, 1.8);
    expect(lrc.first.adlib.single.end, 3.0);
    expect(lrc.last.words, isEmpty);
    expect(parseTtml('<p begin="1500ms">x</p>').single.timeSec, 1.5);
  });

  test('a stream cut short keeps the events that arrived whole', () {
    final got = parseLyricsStream('event: metadata\ndata: {}\n\nevent: provider\r\n'
        'data: {"provider":"qq","results":{"lyrics":"x"}}\r\n\r\nevent: provider\ndata: {"prov');
    expect(got, {'qq': {'lyrics': 'x'}});
  });

  test('the saved order comes back, with new sources in their default place', () {
    final saved = decodeLyricSources('lrclib-line,d_better-syllable,nada-line,lrclib-line');
    expect(saved.length, kLyricSources.length);
    expect(saved.first.$1.key, 'lrclib-line');
    expect(saved.firstWhere((e) => e.$1.key == 'better-syllable').$2, isFalse);
    expect(decodeLyricSources(encodeLyricSources(saved)), saved);
    expect(decodeLyricSources(''), [for (final s in kLyricSources) (s, s.onByDefault)]);
  });

  test('the order and the switches decide which lyrics win', () async {
    debugDisableClientLyricsDiskCache = true;
    var streams = 0;
    debugClientLyricsHttp = MockClient((req) async {
      String event(String name, Map<String, String> body) =>
          'event: provider\ndata: ${jsonEncode({'provider': name, 'results': {'lyrics': jsonEncode(body)}})}\n\n';
      if (req.url.path == '/v2/lyrics') {
        streams++;
        expect(req.bodyFields['videoId'], 'abcdefghijk');
        return http.Response.bytes(
          utf8.encode(event('golyrics', {
                'ttml': '<p begin="1"><span begin="1" end="2">Bet</span><span begin="2" end="3">ter</span></p>',
              }) +
              event('qq', {'lyrics': _qrc})),
          200,
        );
      }
      if (req.url.host == 'lrclib.net' && req.url.path == '/api/get') {
        return http.Response(
          jsonEncode({'id': 1, 'trackName': 'Song', 'artistName': 'Band', 'duration': 80, 'syncedLyrics': '[00:08.90]Yeah\n[00:09.80]Deko'}),
          200,
        );
      }
      return http.Response('', 404);
    });
    const track = Track(source: 'youtube', id: 'abcdefghijk', title: 'Song', artist: 'Band', durationSec: 80, url: '');
    // [first] goes above the default order.
    LyricSourceList order(String first) => decodeLyricSources('$first,${encodeLyricSources(defaults)}');
    Future<String?> winner(String first) async {
      lyricSources.value = order(first);
      clearClientLyricsResolverState();
      return (await resolveLyricsLocally(track))?.$2;
    }

    expect(await winner(''), 'Better Lyrics');
    expect(await winner('d_better-syllable,d_better-line'), 'QQ Music');
    // Without its syllable row, the line row still serves the same lyrics, by line.
    lyricSources.value = order('d_better-syllable,d_qq-word');
    clearClientLyricsResolverState();
    final byLine = await resolveLyricsLocally(track);
    expect(byLine!.$2, 'Better Lyrics');
    expect(hasWordTiming(byLine.$1.synced), isFalse);
    expect(await winner('lrclib-line'), 'LRCLIB');
    final before = streams;
    expect(await winner('d_better-syllable,d_better-line,d_qq-word,d_kugou-line,d_lrclib-line,d_lrclib-plain'), isNull);
    expect(streams, before);
  });

  testWidgets('the dialog turns a source off and moves it', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: LyricSourcesDialog()));
    await tester.pumpAndSettle();
    expect(find.text('Fontes das letras'), findsOneWidget);
    final up = find.byTooltip('Subir');
    final down = find.byTooltip('Descer');
    expect(tester.widget<IconButton>(find.ancestor(of: up.first, matching: find.byType(IconButton))).onPressed, isNull);
    await tester.tap(down.first);
    await tester.pumpAndSettle();
    expect(lyricSources.value[1].$1.key, 'better-syllable');
    await tester.tap(find.byType(PolySettingsSwitch).first);
    await tester.pumpAndSettle();
    expect(lyricSources.value.first, (kLyricSources[1], false));
    expect(tester.takeException(), isNull);
  });
}
