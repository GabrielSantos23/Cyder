import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waveform/desktop/desktop_dialogs.dart' show showDesktopAddToPlaylistDialog;
import 'package:waveform/i18n.dart' show tr;
import 'package:waveform/spotify_mode.dart';
import 'package:waveform/src/rust/api/core.dart' show Track;
import 'package:waveform/src/rust/api/library.dart' show PlaylistInfo;
import 'package:waveform/src/rust/api/spotify.dart' hide spotifyLibrary;
import 'package:waveform/src/rust/frb_generated.dart';

class _Core implements RustLibApi {
  final sent = <String>[];
  int added = 1;

  @override
  dynamic noSuchMethod(Invocation i) {
    final a = i.namedArguments;
    switch (i.memberName) {
      case #crateApiLibraryPlaylists:
        return Future.value(<PlaylistInfo>[]);
      case #crateApiLibraryGetSetting:
        return Future<String?>.value();
      case #crateApiSpotifySpotifyMatch:
        return Future<String?>.value(a[#id] == 'unknown' ? null : 'sp-${a[#id]}');
      case #crateApiSpotifySpotifyAddToPlaylist:
        sent.add('${a[#playlist]} ${(a[#ids] as List<String>).join(',')}');
        return added < 0 ? Future<int>.error('offline') : Future<int>.value(added);
    }
    return super.noSuchMethod(i);
  }
}

SpotifyItem _list(String id, String name, {bool canEdit = true}) =>
    SpotifyItem(id: id, kind: 'playlist', name: name, by: 'x', canEdit: canEdit);

void main() {
  final core = _Core();
  setUpAll(() => RustLib.initMock(api: core));
  setUp(() {
    core.sent.clear();
    core.added = 1;
    spotifyActive.value = true;
    spotifyLibrary.value = [_list('m', 'Minha'), _list('o', 'De outra pessoa', canEdit: false)];
  });
  tearDown(() {
    spotifyActive.value = false;
    spotifyLibrary.value = null;
  });

  Future<bool? Function()> open(WidgetTester tester, String source, String id) async {
    bool? result;
    final track = Track(source: source, id: id, title: 'T', artist: 'A', durationSec: 1, url: '');
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (ctx) => TextButton(
            onPressed: () async => result = await showDesktopAddToPlaylistDialog(ctx, [track]),
            child: const Text('OPEN'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('OPEN'));
    await tester.pumpAndSettle();
    return () => result;
  }

  testWidgets('a song goes to an editable playlist of the account', (tester) async {
    final result = await open(tester, 'youtube', 'b');
    expect(find.text('De outra pessoa'), findsNothing);
    await tester.tap(find.text('Minha'));
    await tester.pumpAndSettle();
    expect(core.sent, ['m sp-b']);
    expect(result(), isTrue);
    expect(find.text(tr('Adicionado a «{n}»').replaceAll('{n}', 'Minha')), findsOneWidget);
  });

  testWidgets('a repeated song is said to be there already', (tester) async {
    core.added = 0;
    await open(tester, 'spotify', 'a');
    await tester.tap(find.text('Minha'));
    await tester.pumpAndSettle();
    expect(find.text(tr('Já está em «{n}»').replaceAll('{n}', 'Minha')), findsOneWidget);
  });

  testWidgets('failures keep the dialog open and say why', (tester) async {
    await open(tester, 'youtube', 'unknown');
    await tester.tap(find.text('Minha'));
    await tester.pumpAndSettle();
    expect(core.sent, isEmpty);
    expect(find.text(tr('O Spotify não tem esta música')), findsOneWidget);
    expect(find.text('Minha'), findsOneWidget);
  });

  testWidgets('an offline account keeps the dialog open', (tester) async {
    core.added = -1;
    final result = await open(tester, 'spotify', 'a');
    await tester.tap(find.text('Minha'));
    await tester.pumpAndSettle();
    expect(result(), isNull);
    expect(find.text(tr('Não deu certo')), findsOneWidget);
    expect(find.text('Minha'), findsOneWidget);
  });

  testWidgets('with Spotify off only the app playlists show', (tester) async {
    spotifyActive.value = false;
    await open(tester, 'youtube', 'b');
    expect(find.text('Minha'), findsNothing);
  });
}
