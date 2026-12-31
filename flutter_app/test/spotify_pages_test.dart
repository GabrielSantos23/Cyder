import 'dart:async';

import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryMouseButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waveform/client_album_resolver.dart' show ArtistAlbumSummary;
import 'package:waveform/desktop/desktop_search_and_detail_views.dart';
import 'package:waveform/desktop/desktop_theme_tokens.dart';
import 'package:waveform/desktop/library_shelf.dart' show closedShelves;
import 'package:waveform/desktop/track_drag.dart';
import 'package:waveform/i18n.dart' show appLang;
import 'package:waveform/spotify_mode.dart';
import 'package:waveform/src/rust/api/core.dart' show Track;
import 'package:waveform/src/rust/api/spotify.dart' hide spotifyLibrary;
import 'package:waveform/src/rust/frb_generated.dart';

import 'support/web_core.dart' show WebRustCore;

Track _track(String id, {double sec = 200}) =>
    Track(source: 'spotify', id: id, title: 'T $id', artist: 'A', durationSec: sec, url: 'u:$id');

SpotifyItem _item(String id, String kind, {String? name, bool own = false, String folder = ''}) =>
    SpotifyItem(id: id, kind: kind, name: name ?? '$kind $id', by: 'eu', canEdit: own, own: own, folder: folder);

SpotifyEpisode _episode(String id, {double resume = 0, bool playable = true}) => SpotifyEpisode(
      track: _track('episode:$id', sec: 3600),
      description: 'sobre $id',
      date: '2026-07-12',
      resumeSec: resume,
      finished: false,
      playable: playable,
    );

class _Core extends WebRustCore {
  final sent = <String>[];
  bool fails = false;
  int friendsAsked = 0;

  Future<T> _do<T>(String what, T answer) async {
    sent.add(what);
    if (fails) throw Exception('offline');
    return answer;
  }

  @override
  dynamic noSuchMethod(Invocation i) {
    final a = i.namedArguments;
    switch (i.memberName) {
      case #crateApiSpotifySpotifySetSaved:
        return _do<void>('saved ${a[#uris]} ${a[#saved]}', null);
      case #crateApiSpotifySpotifyRenamePlaylist:
        return _do<void>('rename ${a[#playlist]} ${a[#name]}', null);
      case #crateApiSpotifySpotifyMoveToFolder:
        return _do<void>('folder ${a[#playlist]} ${a[#folder]}', null);
      case #crateApiSpotifySpotifyDeleteFolder:
        return _do<void>('ungroup ${a[#folder]}', null);
      case #crateApiSpotifySpotifyCreatePlaylist:
        return _do<String>('create ${a[#name]}', 'new');
      case #crateApiSpotifySpotifyRemoveFromPlaylist:
        return _do<void>('remove ${a[#playlist]} ${a[#ids]}', null);
      case #crateApiSpotifySpotifyMoveInPlaylist:
        return _do<void>('move ${a[#playlist]} ${a[#id]} ${a[#target]}', null);
      case #crateApiSpotifySpotifyOpen:
        return Future.value(SpotifyCollection(
          item: _item(a[#id] as String, 'playlist', own: true),
          tracks: [_track('1'), _track('2'), _track('3')],
        ));
      case #crateApiSpotifySpotifyBrowse:
        return _do('browse ${a[#uri]}', SpotifyBrowsePage(
          title: 'x',
          shelves: [if (a[#uri] != null) SpotifyShelf(title: 'Rock clássico', items: [_item('r', 'playlist')])],
          categories: [
            if (a[#uri] == null)
              const SpotifyCategory(uri: 'spotify:page:rock', title: 'Rock', color: '#FFFFFF'),
          ],
        ));
      case #crateApiSpotifySpotifyShow:
        return _do('show ${a[#id]}', SpotifyShow(
          item: _item('s', 'show', name: 'Meu podcast'),
          description: 'Conversas',
          saved: false,
          episodes: [_episode('a', resume: 1800), _episode('b', playable: false)],
          total: 3,
        ));
      case #crateApiSpotifySpotifyEpisodes:
        return _do('episodes ${a[#offset]}', [_episode('c')]);
      case #crateApiSpotifySpotifyJam:
        return Future<SpotifyJam?>.value();
      case #crateApiSpotifySpotifyJamStart:
        return _do('jam', const SpotifyJam(id: 'j', link: 'https://open.spotify.com/j', members: ['Ana'], host: true));
      case #crateApiSpotifySpotifyFriends:
        friendsAsked++;
        return Future.value(<SpotifyFriend>[]);
      case #crateApiSpotifySpotifyLikedIds:
        return Future.value(<String>[]);
      case #crateApiSpotifySpotifyLibrary:
        return Future.value(spotifyLibrary.value);
    }
    return super.noSuchMethod(i);
  }
}

void main() {
  final core = _Core();
  late DesktopNavController nav;
  setUpAll(() => RustLib.initMock(api: core));
  setUp(() {
    nav = DesktopNavController();
    core
      ..sent.clear()
      ..fails = false;
    appLang.value = 'pt';
    spotifyActive.value = true;
    spotifyLibrary.value = [
      _item('collection', 'playlist'),
      _item('p', 'playlist', name: 'Minha', own: true),
      _item('f', 'folder', name: 'Treino'),
      _item('q', 'playlist', name: 'Corrida', own: true, folder: 'f'),
      _item('al', 'album', name: 'Disco'),
      _item('ar', 'artist', name: 'Banda'),
    ];
  });
  tearDown(() {
    nav.dispose();
    spotifyActive.value = false;
    spotifyLibrary.value = null;
    closedShelves.value = const {};
  });

  List<String> ids() => [for (final i in spotifyLibrary.value!) i.id];

  Future<void> show(WidgetTester tester, Widget child) async {
    tester.view.physicalSize = const Size(1280, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: DesktopNavScope(nav: nav, child: child))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
  }

  group('changes to the library', () {
    test('show at once and reach the account', () async {
      final album = _item('n', 'album');
      final saving = saveOnSpotify(album, true);
      expect(ids().indexOf('n'), 1, reason: 'after the liked songs');
      await saving;
      await renameOnSpotify(savedPlaylist('p')!, 'Nova');
      await moveToFolderOnSpotify(savedPlaylist('p')!, 'f');
      expect((savedPlaylist('p')!.name, savedPlaylist('p')!.folder), ('Nova', 'f'));
      await deleteFolderOnSpotify(_find('f'));
      expect(savedPlaylist('q')!.folder, '', reason: 'its playlists stay');
      await saveOnSpotify(savedPlaylist('q')!, false);
      expect(ids(), isNot(contains('q')));
      expect(core.sent, [
        'saved [spotify:album:n] true',
        'rename p Nova',
        'folder p f',
        'ungroup f',
        'saved [spotify:playlist:q] false',
      ]);
    });

    test('come back when Spotify refuses them', () async {
      core.fails = true;
      final before = spotifyLibrary.value;
      await expectLater(saveOnSpotify(_find('p'), false), throwsException);
      await expectLater(renameOnSpotify(_find('p'), 'x'), throwsException);
      expect(spotifyLibrary.value, before);
    });

    test('following an artist finds it by name', () async {
      expect(followsOnSpotify(' banda'), isTrue);
      await followOnSpotify('Banda', false);
      expect(core.sent, ['saved [spotify:artist:ar] false']);
      expect(followsOnSpotify('Banda'), isFalse);
    });
  });

  test('white text can be read on every category colour', () {
    for (final hex in ['#FFFFFF', '#F59B23', '#1E3264', 'nada']) {
      expect(1.05 / (readableUnderWhite(hex).computeLuminance() + 0.05), greaterThanOrEqualTo(4.5));
    }
  });

  testWidgets('the library has its kinds, and folders open inside', (tester) async {
    await show(
      tester,
      CustomScrollView(slivers: [SpotifyLibrarySection(nav: nav, query: '', side: 22)]),
    );
    expect(find.text('Minha'), findsOneWidget);
    expect(find.text('Corrida'), findsNothing, reason: 'it is inside the folder');
    await tester.tap(find.text('Treino'));
    await tester.pump();
    expect(find.text('Corrida'), findsOneWidget);
    expect(find.text('Minha'), findsNothing);
    await tester.tap(find.text('Treino'));
    await tester.pump();
    await tester.tap(find.text('Álbuns'));
    await tester.pump();
    expect(find.text('Disco'), findsOneWidget);
    await tester.tap(find.text('Podcasts e audiolivros'));
    await tester.pump();
    expect(find.text('Nada salvo aqui ainda'), findsOneWidget);
    await tester.tap(find.text('Playlists'));
    await tester.pump();

    await tester.tap(find.text('Nova playlist'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Praia');
    await tester.tap(find.text('Criar'));
    await tester.pumpAndSettle();
    expect(core.sent, ['create Praia']);
    expect(ids().indexOf('new'), 1);
  });

  testWidgets('deleting a playlist asks first', (tester) async {
    await show(
      tester,
      CustomScrollView(slivers: [SpotifyLibrarySection(nav: nav, query: '', side: 22)]),
    );
    await tester.tap(find.text('Minha'), buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Excluir'));
    await tester.pumpAndSettle();
    expect(core.sent, isEmpty);
    expect(find.textContaining('«Minha» sai da sua conta'), findsOneWidget);
    await tester.tap(find.text('Excluir').last);
    await tester.pumpAndSettle();
    expect(core.sent, ['saved [spotify:playlist:p] false']);
    expect(find.text('Minha'), findsNothing);
  });

  testWidgets('the search page starts with categories; a failure can be tried again', (tester) async {
    core.fails = true;
    await show(tester, DesktopSearchView(nav: nav, submitSeq: 0, onClearSearch: () {}));
    expect(find.text('Não foi possível carregar do Spotify'), findsOneWidget);
    core.fails = false;
    await tester.tap(find.text('Tentar de novo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rock'));
    expect(nav.tab, DesktopNavTab.collection);

    await show(
      tester,
      DesktopSpotifyCategoryView(nav: nav, category: nav.activeCollection! as SpotifyCategory),
    );
    expect(find.text('Rock clássico'), findsOneWidget);
    expect(core.sent.last, 'browse spotify:page:rock');
  });

  testWidgets('a podcast shows its episodes, more of them, and can be saved', (tester) async {
    await show(
      tester,
      DesktopSpotifyShowView(
        nav: nav,
        show: const ArtistAlbumSummary(
          id: 'spotify:show:s', source: 'spotify', catalogId: 's', title: 'Meu podcast', artist: 'eu', kind: 'show'),
      ),
    );
    expect(find.text('T episode:a'), findsOneWidget);
    expect(find.text('12 de jul. de 2026 · Faltam 30 min'), findsOneWidget);
    expect(find.text('12 de jul. de 2026 · Só para quem comprou'), findsOneWidget);
    await tester.tap(find.text('Carregar mais'));
    await tester.pump();
    await tester.pump();
    expect(find.text('T episode:c'), findsOneWidget);
    expect(find.text('Carregar mais'), findsNothing);
    await tester.tap(find.byTooltip('Salvar na biblioteca'));
    await tester.pump();
    expect(core.sent, ['show s', 'episodes 2', 'saved [spotify:show:s] true']);
    expect(find.byTooltip('Remover da biblioteca'), findsOneWidget);
  });

  testWidgets('songs of an own playlist change place, and go back when refused', (tester) async {
    await show(
      tester,
      DesktopAlbumView(
        nav: nav,
        seedTrack: _track('seed'),
        catalogAlbum: spotifySummary(_find('p')),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    List<String> order() => [for (final d in tester.widgetList<TrackDrag>(find.byType(TrackDrag))) d.track.id];
    expect(order(), ['1', '2', '3']);
    expect(find.text('Minha'), findsOneWidget, reason: 'the name the library has now');

    Future<void> drag() async {
      final g = await tester.startGesture(
        tester.getCenter(find.text('T 1')),
        kind: PointerDeviceKind.mouse,
      );
      await g.moveBy(const Offset(0, 30));
      await g.moveTo(tester.getCenter(find.text('T 3')));
      await tester.pump();
      await g.up();
      await tester.pump();
    }

    core.fails = true;
    await drag();
    await tester.pump();
    expect(order(), ['1', '2', '3']);
    core.fails = false;
    await drag();
    expect(order(), ['2', '3', '1']);
    expect(core.sent, ['move p 1 3', 'move p 1 3']);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('a Jam copies its invite and names who is in it', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    await show(
      tester,
      Builder(builder: (c) => TextButton(onPressed: () => showSpotifyFriends(c), child: const Text('OPEN'))),
    );
    await tester.tap(find.text('OPEN'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Iniciar uma Jam'));
    await tester.pumpAndSettle();
    expect(copied, 'https://open.spotify.com/j');
    expect(find.text('Na Jam: Ana'), findsOneWidget);
    expect(find.text('Encerrar a Jam'), findsOneWidget);
    expect(find.textContaining('Ninguém por aqui'), findsOneWidget);
    expect(core.friendsAsked, 1, reason: 'the list does not load again with the rest');
  });
}

SpotifyItem _find(String id) => spotifyLibrary.value!.firstWhere((i) => i.id == id);
