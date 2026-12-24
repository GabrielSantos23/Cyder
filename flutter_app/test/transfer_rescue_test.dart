import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waveform/i18n.dart';
import 'package:waveform/import_page.dart';
import 'package:waveform/src/rust/api/core.dart' show Track;
import 'package:waveform/src/rust/api/import.dart';
import 'package:waveform/src/rust/api/library.dart' show PlaylistInfo;
import 'package:waveform/src/rust/frb_generated.dart';
import 'support/web_core.dart';

class _RescueFakeCore extends WebRustCore {
  final Map<String, String> settings = {};
  final List<Track> favs = [];
  final List<PlaylistInfo> pls = [];
  ImportJob? currentJob;
  ImportList? nextFetchList;
  ImportList? lastStartedList;
  void Function(ImportList list, String name, bool like)? onImportStart;

  @override
  Future<String?> crateApiLibraryGetSetting({required String key}) async =>
      settings[key];

  @override
  Future<void> crateApiLibrarySetSetting({
    required String key,
    required String value,
  }) async {
    settings[key] = value;
  }

  @override
  Future<List<Track>> crateApiLibraryFavorites() async => List<Track>.of(favs);

  @override
  Future<void> crateApiLibraryLikeTracks({required List<Track> tracks}) async {
    for (final t in tracks) {
      if (!favs.any((x) => x.source == t.source && x.id == t.id)) {
        favs.add(t);
      }
    }
  }

  @override
  Future<List<PlaylistInfo>> crateApiLibraryPlaylists() async =>
      List<PlaylistInfo>.of(pls);

  @override
  Future<void> crateApiLibraryAddTracksToPlaylist({
    required String id,
    required List<Track> tracks,
  }) async {
    // Mirror real Rust `add_tracks_to_playlist` (library.rs:948) which prepends!
    final idx = pls.indexWhere((p) => p.id == id);
    if (idx < 0) return;
    final existing = pls[idx].tracks;
    final prepended = <Track>[];
    for (final t in tracks) {
      if (!existing.any((x) => x.source == t.source && x.id == t.id) &&
          !prepended.any((x) => x.source == t.source && x.id == t.id)) {
        prepended.add(t);
      }
    }
    pls[idx] = PlaylistInfo(
      id: pls[idx].id,
      name: pls[idx].name,
      tracks: [...prepended, ...existing],
    );
  }

  @override
  Future<void> crateApiLibraryReorderPlaylistTracks({
    required String id,
    required List<Track> tracks,
  }) async {
    final idx = pls.indexWhere((p) => p.id == id);
    if (idx < 0) return;
    pls[idx] = PlaylistInfo(
      id: pls[idx].id,
      name: pls[idx].name,
      tracks: List<Track>.of(tracks),
    );
  }

  @override
  Future<void> crateApiLibraryReorderFavorites({
    required List<Track> tracks,
  }) async {
    favs
      ..clear()
      ..addAll(tracks);
  }

  @override
  Future<Track> crateApiCoreTrackFromLink({
    required String source,
    required String id,
    required String title,
    required String artist,
    String? artwork,
  }) async =>
      Track(
        source: source,
        id: id,
        title: title,
        artist: artist,
        artwork: artwork,
        durationSec: 0.0,
        url: 'http://127.0.0.1/stream/$source/$id',
      );

  @override
  Future<ImportList> crateApiImportImportFetch({required String link}) async =>
      nextFetchList!;

  @override
  Future<void> crateApiImportImportStart({
    required ImportList list,
    required String name,
    required bool like,
  }) async {
    lastStartedList = list;
    onImportStart?.call(list, name, like);
  }

  @override
  Future<ImportJob?> crateApiImportImportStatus() async => currentJob;

  @override
  Future<void> crateApiImportImportClear() async {
    currentJob = null;
  }

  void reset() {
    settings.clear();
    favs.clear();
    pls.clear();
    currentJob = null;
    nextFetchList = null;
    lastStartedList = null;
    onImportStart = null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final fake = _RescueFakeCore();

  setUpAll(() {
    RustLib.initMock(api: fake);
  });

  setUp(() {
    appLang.value = 'pt';
    fake.reset();
  });

  tearDown(() {
  });

  testWidgets('Plain-text import promotes service to selected native tab (spotify/youtube/soundcloud)', (tester) async {
    fake.nextFetchList = const ImportList(
      service: 'text',
      name: 'Importação de lista',
      items: [
        ImportItem(title: 'Bohemian Rhapsody', artist: 'Queen', durationSec: 0, track: null),
      ],
    );
    fake.onImportStart = (list, name, like) {
      fake.pls.add(PlaylistInfo(id: 'pl_txt_sp', name: name, tracks: const []));
      fake.currentJob = ImportJob(
        running: false,
        cancelled: false,
        name: name,
        playlistId: 'pl_txt_sp',
        total: 1,
        done: 1,
        found: 1,
        notFound: const [],
        failed: const [],
        waiting: false,
      );
    };

    await tester.pumpWidget(const MaterialApp(home: ImportPage()));
    await tester.pumpAndSettle();

    // Select Spotify tab before fetching a plain-text list.
    await tester.tap(find.text('Spotify'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, 'Queen — Bohemian Rhapsody');
    await tester.pump();
    await tester.tap(find.text('Encontrar'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Transferir'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pumpAndSettle();

    expect(fake.lastStartedList, isNotNull);
    expect(fake.lastStartedList!.service, 'spotify');
  });
}
