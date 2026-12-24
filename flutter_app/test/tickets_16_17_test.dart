import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:waveform/audio.dart';
import 'package:waveform/i18n.dart';
import 'package:waveform/src/rust/api/core.dart';

Track _t(String id) => Track(
      source: 'soundcloud',
      id: id,
      title: 'Track $id',
      artist: 'Artist $id',
      durationSec: 180.0,
      url: '',
    );

void main() {
  group('Ticket #16: shuffle stays in playlist/favorites without jumping to radio', () {
    test('shouldLoopShuffledBaseQueue enables only for shuffled multi-track non-wave queues', () {
      expect(
        shouldLoopShuffledBaseQueue(
          shuffleOn: true,
          isWave: false,
          hasMoreCallback: false,
          inRoom: false,
          baseLen: 46,
        ),
        isTrue,
      );
      expect(
        shouldLoopShuffledBaseQueue(
          shuffleOn: true,
          isWave: false,
          hasMoreCallback: false,
          inRoom: false,
          baseLen: 2,
        ),
        isTrue,
      );
      // Single search track must still allow related radio recommendations.
      expect(
        shouldLoopShuffledBaseQueue(
          shuffleOn: true,
          isWave: false,
          hasMoreCallback: false,
          inRoom: false,
          baseLen: 1,
        ),
        isFalse,
      );
      // Off, My Wave, custom `more`, and shared room keep normal behavior.
      expect(
        shouldLoopShuffledBaseQueue(
          shuffleOn: false,
          isWave: false,
          hasMoreCallback: false,
          inRoom: false,
          baseLen: 46,
        ),
        isFalse,
      );
      expect(
        shouldLoopShuffledBaseQueue(
          shuffleOn: true,
          isWave: true,
          hasMoreCallback: true,
          inRoom: false,
          baseLen: 46,
        ),
        isFalse,
      );
      expect(
        shouldLoopShuffledBaseQueue(
          shuffleOn: true,
          isWave: false,
          hasMoreCallback: false,
          inRoom: true,
          baseLen: 46,
        ),
        isFalse,
      );
    });

    test('buildNextShuffledRound keeps only base tracks and avoids repeating tail track', () {
      final base2 = [_t('a'), _t('b')];
      for (var seed = 0; seed < 50; seed++) {
        final next = buildNextShuffledRound(
          base2,
          avoidFirstKey: 'soundcloud:b',
          rng: math.Random(seed),
        );
        expect(next.length, 2);
        expect(next.first.id, 'a');
        expect(next.map((e) => e.id).toSet(), {'a', 'b'});
      }

      final base46 = [for (var i = 0; i < 46; i++) _t('fav_$i')];
      final round = buildNextShuffledRound(
        base46,
        avoidFirstKey: 'soundcloud:fav_45',
        rng: math.Random(42),
      );
      expect(round.length, 46);
      expect(round.first.id, isNot('fav_45'));
      expect(round.map((e) => e.id).toSet(), base46.map((e) => e.id).toSet());

      expect(buildNextShuffledRound([_t('only')]), isEmpty);
      expect(buildNextShuffledRound(const []), isEmpty);
    });
  });

  group('Ticket #17: language switching translates all tr() strings', () {
    tearDown(() {
      appLang.value = 'pt';
    });

    test('background animation pause settings from ticket #17 video translate cleanly', () {
      appLang.value = 'en';
      expect(tr('Minimizado'), 'Minimized');
      expect(tr('Sempre'), 'Always');

      appLang.value = 'pt';
      expect(tr('Sempre'), 'Sempre');
    });

    test('every static Cyrillic tr(...) call across lib/ has an English translation', () {
      final libDir = Directory('lib');
      expect(libDir.existsSync(), isTrue);

      final cyrRe = RegExp(r'[А-Яа-яЁё]');
      final trCallRe = RegExp(
        r"""\btr\(\s*((?:(['"])(?:\\.|(?!\2).)*\2\s*)+),?\s*\)""",
        dotAll: true,
      );
      final strLitRe = RegExp(r"""(['"])((?:\\.|(?!\1).)*)\1""");

      appLang.value = 'en';
      final missing = <String>[];
      for (final entity in libDir.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final norm = entity.path.replaceAll('\\', '/');
        if (norm.endsWith('/i18n.dart') || norm.contains('/src/rust/')) continue;

        final text = entity.readAsStringSync();
        for (final m in trCallRe.allMatches(text)) {
          final parts = <String>[];
          var hasInterp = false;
          for (final sm in strLitRe.allMatches(m.group(1)!)) {
            final raw = sm.group(2)!;
            if (raw.contains(r'$')) hasInterp = true;
            parts.add(
              raw
                  .replaceAll(r"\'", "'")
                  .replaceAll(r'\"', '"')
                  .replaceAll(r'\n', '\n'),
            );
          }
          if (hasInterp) continue;
          final key = parts.join();
          if (!cyrRe.hasMatch(key) || key == 'Idioma / Language') continue;
          final translated = tr(key);
          if (translated == key || cyrRe.hasMatch(translated)) {
            missing.add('$norm: $key -> $translated');
          }
        }
      }
      expect(
        missing,
        isEmpty,
        reason: 'Found untranslated tr(...) calls:\n${missing.take(20).join('\n')}',
      );
    });
  });
}
