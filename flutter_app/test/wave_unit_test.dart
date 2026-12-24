
import 'package:flutter_test/flutter_test.dart';
import 'package:waveform/smart_wave.dart';
import 'package:waveform/src/rust/api/library.dart';
import 'package:waveform/src/rust/frb_generated.dart';
import 'package:waveform/tile_order.dart';
import 'support/web_core.dart';

class _FakeLibraryCore extends WebRustCore {
  final Map<String, String> settings = {};
  final List<FollowedArtist> followedList = [];

  @override
  Future<String?> crateApiLibraryGetSetting({required String key}) async => settings[key];

  @override
  Future<void> crateApiLibrarySetSetting({
    required String key,
    required String value,
  }) async {
    settings[key] = value;
  }

  @override
  Future<List<PlaylistInfo>> crateApiLibraryPlaylists() async => const [];

  @override
  Future<List<FollowedArtist>> crateApiLibraryFollowed() async =>
      List<FollowedArtist>.of(followedList);

  @override
  Future<bool> crateApiLibraryFollowArtist({
    required String source,
    required String name,
    String? avatar,
  }) async {
    if (!followedList.any((a) => a.source == source && a.name == name)) {
      followedList.add(FollowedArtist(source: source, name: name, avatar: avatar));
    }
    return true;
  }

  @override
  Future<bool> crateApiLibraryUnfollowArtist({
    required String source,
    required String name,
  }) async {
    followedList.removeWhere((a) => a.source == source && a.name == name);
    return false;
  }
}

void main() {
  late _FakeLibraryCore fakeCore;

  setUpAll(() {
    fakeCore = _FakeLibraryCore();
    RustLib.initMock(api: fakeCore);
  });

  setUp(() {
    fakeCore.settings.clear();
    fakeCore.followedList.clear();
    TileOrder.instance.resetForTest();
    waveMood.value = 0;
    waveCharacter.value = 0;
    waveDurationFilter.value = true;
    waveShowStreak.value = false;
    waveListenedCount.value = 0;
    waveStreak.value = const WaveStreakState();
    waveBans.value = const [];
  });

  group('smart_wave state & normalization', () {
    test('matchesArtistName normalizes case, yo/e and featuring suffixes', () {
      expect(matchesArtistName('Молчат ёжики', 'молчат ежики'), isTrue);
      expect(matchesArtistName('SALUKI feat. 104', 'saluki'), isTrue);
      expect(matchesArtistName('Lil Peep & Lil Tracy', 'Lil Peep'), isTrue);
      expect(matchesArtistName('Nirvana', 'Radiohead'), isFalse);
      expect(matchesArtistName('', 'Nirvana'), isFalse);
    });

    test('recordWaveOutcome updates streak only when inWave is true', () {
      recordWaveOutcome('complete', inWave: false);
      expect(waveStreak.value.streak, 0);

      recordWaveOutcome('complete', inWave: true);
      recordWaveOutcome('complete', inWave: true);
      expect(waveStreak.value.streak, 2);
      expect(waveStreak.value.best, 2);

      recordWaveOutcome('skip', inWave: true);
      expect(waveStreak.value.streak, 0);
      expect(waveStreak.value.best, 2);
    });

    test('WaveArtistSuggestion copyWith', () async {
      const s = WaveArtistSuggestion(
        name: 'SALUKI',
        ak: 'saluki',
        source: 'soundcloud',
        followed: false,
        reason: 'Parecido com Скриптонит',
      );
      final updated = s.copyWith(followed: true, reason: 'Selecionado');
      expect(updated.followed, isTrue);
      expect(updated.name, 'SALUKI');
      expect(updated.reason, 'Selecionado');
    });
  });

  group('TileOrder sync JSON & pinned arrangement', () {

    test('arrange keeps pinned slots stationary when new playlists arrive or tracks grow', () async {
      await TileOrder.instance.togglePin('pl_pin');
      final order1 = TileOrder.instance.arrange({
        favTileId: 5,
        'pl_pin': 3,
        'pl_b': 2,
      });
      expect(order1, [favTileId, 'pl_pin', 'pl_b']);

      // Add pl_c and grow pl_b while pl_pin stays pinned at index 1.
      final order2 = TileOrder.instance.arrange({
        favTileId: 5,
        'pl_pin': 10,
        'pl_b': 4,
        'pl_c': 1,
      });
      expect(order2[1], 'pl_pin');
      expect(order2.indexOf('pl_b') < order2.indexOf(favTileId), isTrue);
      expect(order2.contains('pl_c'), isTrue);

      // Removing a playlist prunes it from order and pinned set.
      final order3 = TileOrder.instance.arrange({favTileId: 5, 'pl_b': 4});
      expect(order3.contains('pl_pin'), isFalse);
      expect(TileOrder.instance.isPinned('pl_pin'), isFalse);
    });
  });

}
