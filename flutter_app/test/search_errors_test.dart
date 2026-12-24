
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waveform/desktop/desktop_search_and_detail_views.dart'
    show DesktopSearchView;
import 'package:waveform/desktop/desktop_theme_tokens.dart'
    show DesktopNavController, DesktopNavScope;
import 'package:waveform/i18n.dart' show appLang;
import 'package:waveform/main.dart' show friendlyError;
import 'package:waveform/search_source_preset.dart';
import 'package:waveform/src/rust/api/core.dart' show Track;
import 'package:waveform/src/rust/frb_generated.dart';
import 'support/web_core.dart';

class _MockSearchRustCore extends WebRustCore {
  final Map<String, String> settings = {};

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
  Future<List<Track>> crateApiCoreSearchIn({
    required String query,
    required String source,
  }) async {
    throw Exception('network error: Spotify: muitas solicitações (429)');
  }

  @override
  Future<List<String>> crateApiLibrarySearchHistory() async => const [];

  @override
  Future<void> crateApiLibraryRememberSearch({required String query}) async {}
}

void main() {
  late _MockSearchRustCore mockCore;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    mockCore = _MockSearchRustCore();
    RustLib.initMock(api: mockCore);
  });

  setUp(() async {
    appLang.value = 'pt';
    mockCore.settings.clear();
    resetSearchSourcePresetForTest();
  });

  tearDown(() async {
    resetSearchSourcePresetForTest();
  });

  group('resolveQuickSearchSources anti-spam guard', () {
    test('never includes spotify when includeSpotify is false', () {
      expect(
        resolveQuickSearchSources('spotify', includeSpotify: false),
        isEmpty,
      );
      expect(
        resolveQuickSearchSources('all', includeSpotify: false),
        ['soundcloud', 'youtube'],
      );
      expect(
        resolveQuickSearchSources('soundcloud', includeSpotify: false),
        ['soundcloud'],
      );
      expect(
        resolveQuickSearchSources('youtube', includeSpotify: false),
        ['youtube'],
      );
      expect(
        resolveQuickSearchSources('bandcamp', includeSpotify: false),
        ['bandcamp'],
      );

      customSearchPreset.value = const CustomSearchPreset(
        name: 'Mix',
        sources: ['soundcloud', 'bandcamp', 'spotify'],
      );
      expect(
        resolveQuickSearchSources('custom', includeSpotify: false),
        ['soundcloud', 'bandcamp'],
      );

      customSearchPreset.value = const CustomSearchPreset(
        name: 'Only Spotify',
        sources: ['spotify'],
      );
      expect(
        resolveQuickSearchSources('custom', includeSpotify: false),
        isEmpty,
      );
    });

    test('includes spotify only when includeSpotify is explicitly true', () {
      expect(
        resolveQuickSearchSources('spotify', includeSpotify: true),
        ['spotify'],
      );
      expect(
        resolveQuickSearchSources('all', includeSpotify: true),
        ['soundcloud', 'youtube', 'spotify'],
      );
      customSearchPreset.value = const CustomSearchPreset(
        name: 'Mix',
        sources: ['bandcamp', 'spotify'],
      );
      expect(
        resolveQuickSearchSources('custom', includeSpotify: true),
        ['bandcamp', 'spotify'],
      );
    });
  });

  group('friendlyError clear messages', () {
    test('maps Spotify 429, geo-block/403/451, not-found, and generic network errors', () {
      expect(
        friendlyError(Exception('network error: Spotify: muitas solicitações (429)')),
        'O Spotify limitou as solicitações temporariamente — espere um minuto e tente de novo',
      );
      expect(
        friendlyError(Exception('Spotify GQL 429 Too Many Requests')),
        'O Spotify limitou as solicitações temporariamente — espere um minuto e tente de novo',
      );
      expect(
        friendlyError(Exception('network error: Spotify: indisponível na sua rede (bloqueio geográfico/VPN)')),
        'O Spotify não está disponível na sua rede — ligue a VPN',
      );
      expect(
        friendlyError(Exception('HTTP 403 Forbidden')),
        'O Spotify não está disponível na sua rede — ligue a VPN',
      );
      expect(
        friendlyError(Exception('HTTP 451 Unavailable For Legal Reasons')),
        'O Spotify não está disponível na sua rede — ligue a VPN',
      );
      expect(
        friendlyError(Exception('nada encontrado')),
        'Nada encontrado',
      );
      expect(
        friendlyError(Exception('network error: error sending request')),
        'Sem conexão com o serviço — verifique a internet e tente de novo',
      );
    });
  });

  group('DesktopSearchView error surfacing', () {
    testWidgets('shows friendly Spotify error instead of silently rendering empty state', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      mockCore.settings[kSearchSourceLastSettingKey] = 'spotify';
      debugLocalSearchInOverride = ({required query, required source}) async {
        throw Exception('network error: Spotify: muitas solicitações (429)');
      };

      final nav = DesktopNavController();
      addTearDown(nav.dispose);
      nav.setSearchQuery('lil peep');

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          home: DesktopNavScope(
            nav: nav,
            child: Scaffold(
              body: DesktopSearchView(
                nav: nav,
                submitSeq: 1,
                onClearSearch: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(
        find.text(
          'O Spotify limitou as solicitações temporariamente — espere um minuto e tente de novo',
        ),
        findsOneWidget,
      );
      expect(find.text('Nada encontrado'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
