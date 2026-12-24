// «Onda em comum»: a wave from my likes and a friend's — what SoundCloud / YouTube play
// after three of mine and three of theirs, interleaved, without anything either of us
// already liked. Started from the home shelf or a friend's profile; plays endlessly.
import 'dart:math';

import 'package:flutter/material.dart';

import 'api.dart';
import 'i18n.dart';
import 'main.dart' show audio;
import 'src/rust/api/core.dart';
import 'src/rust/api/library.dart' show favorites;

String _key(Track t) => '${t.source}:${t.id}';

/// Up to 30 random likes of a friend (the server shows them to friends only).
Future<List<Track>> friendSeeds(String username) async {
  final r = await Api.instance.taste(username);
  return [
    for (final t in await Future.wait([
      for (final s in (r['seeds'] as List? ?? const []))
        if (s is Map<String, dynamic>)
          trackFromLink(
            source: s['source'] as String? ?? '',
            id: s['id'] as String? ?? '',
            title: s['title'] as String? ?? '',
            artist: s['artist'] as String? ?? '',
          ).then<Track?>((x) => x, onError: (_) => null),
    ]))
      ?t,
  ];
}

/// One batch of the shared wave with [username]. Throws [StateError] when neither
/// of us has liked anything yet.
Future<List<Track>> blendWave(String username) async {
  final rnd = Random();
  final (mine, theirs) = (await favorites(), await friendSeeds(username));
  final a = (List.of(mine)..shuffle(rnd)).take(3).toList();
  final b = (List.of(theirs)..shuffle(rnd)).take(3).toList();
  final seeds = [for (var i = 0; i < 3; i++) ...[if (i < a.length) a[i], if (i < b.length) b[i]]];
  if (seeds.isEmpty) throw StateError('no likes');
  final lists = await Future.wait([
    for (final s in seeds) related(source: s.source, id: s.id).then((l) => l, onError: (_) => <Track>[]),
  ]);
  final seen = {for (final t in [...mine, ...theirs]) _key(t)};
  final longest = lists.fold<int>(0, (m, l) => max(m, l.length));
  return [
    for (var i = 0; i < longest; i++)
      for (final l in lists)
        if (i < l.length && seen.add(_key(l[i]))) l[i],
  ];
}

/// Starts the shared wave with a friend (snackbars while it gathers / if it can't).
Future<void> startBlend(BuildContext context, String username, String name) async {
  final m = ScaffoldMessenger.of(context);
  m.showSnackBar(SnackBar(content: Text(tr('Montando a onda em comum com {name}…').replaceAll('{name}', name))));
  try {
    final list = await blendWave(username);
    if (list.isEmpty) throw StateError('empty');
    m.hideCurrentSnackBar();
    await audio.playList(list, 0, more: () => blendWave(username));
  } catch (e) {
    m.hideCurrentSnackBar();
    m.showSnackBar(SnackBar(
      content: Text(e is StateError
          ? tr('Ainda não há com o que montar: curtam algumas faixas cada um')
          : tr('Não deu certo — verifique a internet')),
    ));
  }
}

