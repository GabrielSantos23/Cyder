import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:waveform/auto_playlists.dart';
import 'package:waveform/lyrics_translation.dart';

void main() {
  group('lyrics translation', () {
    late Directory dir;
    final asked = <Uri>[];
    setUp(() {
      asked.clear();
      dir = Directory.systemTemp.createTempSync('translation');
      debugTranslationDir = dir;
    });
    tearDown(() {
      debugTranslationDir = null;
      debugTranslationHttp = null;
      dir.deleteSync(recursive: true);
    });

    void answer(Map<String, Object?> Function(String text) reply) =>
        debugTranslationHttp = MockClient((r) async {
          asked.add(r.url);
          return http.Response.bytes(
            utf8.encode(jsonEncode(reply(r.url.queryParameters['q']!))),
            200,
          );
        });
    Map<String, Object?> ok(String text, String from) => {
          'responseStatus': 200,
          'quotaFinished': false,
          'responseData': {'translatedText': text, 'detectedLanguage': from},
        };

    test('requests stay within the byte limit and repeat no line', () {
      final lines = [for (var i = 0; i < 60; i++) 'ação número ${i % 40} da letra'];
      final chunks = translationChunks([...lines, '♪', '', 'x' * 600]);
      expect(chunks.expand((c) => c), lines.take(40));
      for (final c in chunks) {
        expect(utf8.encode(c.join('\n')).length, lessThanOrEqualTo(500));
      }
    });

    test('a song is asked for once, then read from the disk', () async {
      answer((t) => ok(t.split('\n').map((l) => 'pt $l').join('\n'), 'en'));
      const lines = ['Hello', 'World', 'Hello'];
      const expected = {'Hello': 'pt Hello', 'World': 'pt World'};
      expect(await translateLyricLines(lines, 'pt'), expected);
      expect(await translateLyricLines(lines, 'pt'), expected);
      expect(asked, hasLength(1));
      expect(asked.single.queryParameters.containsKey('de'), isFalse);
    });

    test('lyrics already in the language are left alone', () async {
      answer((t) => ok(t, 'pt'));
      expect(await translateLyricLines(['Olá'], 'pt'), isEmpty);
    });

    test('the daily limit is told apart, and nothing of it is saved', () async {
      answer((_) => {
            'responseStatus': 200,
            'responseData': {
              'translatedText': 'MYMEMORY WARNING: YOU USED ALL AVAILABLE FREE TRANSLATIONS',
            },
          });
      await expectLater(
        translateLyricLines(['Hello'], 'pt'),
        throwsA(isA<TranslationLimitReached>()),
      );
      expect(dir.listSync(), isEmpty);
    });
  });

  test('most played: by plays, then by the latest listen, within the period', () {
    final now = DateTime(2026, 12, 24);
    Map<String, dynamic> heard(String id, int daysAgo) => {
          's': 'spotify',
          'i': id,
          'at': now.subtract(Duration(days: daysAgo)).millisecondsSinceEpoch,
        };
    final log = [
      heard('old', 34), heard('old', 33), heard('old', 32), //
      heard('a', 20), heard('b', 10), heard('c', 9), heard('b', 5), heard('a', 1),
    ];
    final top = mostPlayed(log, now.subtract(const Duration(days: 30)));
    expect([for (final (e, n) in top) (e['i'], n)], [('a', 2), ('b', 2), ('c', 1)]);
  });
}
