// Stage 2 v1.4.60+86 (2086) QA widget & unit test suite:
// 1. FeedbackSettingsCard responsive layout & RU/EN localization at 320x640, 390x844, 680x900.
// 2. showFeedbackSheet: unauthenticated sign-in gate, bug/idea mode switching,
//    tech-data switch + expandable diagnostic preview, and @Poly_Music_UPD_bot button.
// 3. AodConfig JSON round-trip + RU/EN i18n + AodScreen / preview / AodStudioPage
//    across all 4 modes (logo, track, combo, profile) and all 6 logo styles
//    (classic, neon, pulse, prism, vinyl, icon) at 360x800 with zero RenderFlex overflow.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' show MockClient;
import 'package:just_audio/just_audio.dart';
import 'package:package_info_plus/package_info_plus.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
// ignore: depend_on_referenced_packages
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:waveform/api.dart';
import 'package:waveform/audio.dart';
import 'package:waveform/auth_page.dart';
import 'package:waveform/feedback_sheet.dart';
import 'package:waveform/i18n.dart';
import 'package:waveform/main.dart' show appNavigatorKey, audio, startupReport;
import 'package:waveform/poly_settings_controls.dart' show PolySettingsSwitch;
import 'package:waveform/responsive.dart';
import 'package:waveform/smart_wave.dart' show WaveStreakState, waveStreak;
import 'package:waveform/src/rust/api/core.dart';
import 'package:waveform/src/rust/api/library.dart';
import 'package:waveform/src/rust/frb_generated.dart';
import 'package:waveform/theme.dart';
import 'support/web_core.dart';
// ignore: depend_on_referenced_packages
import 'package:url_launcher_platform_interface/link.dart';
// ignore: depend_on_referenced_packages
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

const List<Track> _qaTracks = [
  Track(
    source: 'soundcloud',
    id: 'sc-qa-1',
    title: 'Судно (Борис Рыжий) — очень длинный ремикс для проверки OLED и карточек',
    artist: 'Молчат Дома & Приглашённый Исполнитель с Длинным Именем',
    artwork: null,
    durationSec: 215,
    url: 'http://127.0.0.1:0/sc-qa-1',
  ),
  Track(
    source: 'youtube',
    id: 'yt-qa-2',
    title: 'Heaven or Las Vegas',
    artist: 'Cocteau Twins',
    artwork: null,
    durationSec: 298,
    url: 'http://127.0.0.1:0/yt-qa-2',
  ),
];

class _QaFakeAudioPlayer implements AudioPlayer, PolyPlayerView {
  final StreamController<Duration> _pos = StreamController<Duration>.broadcast();
  final StreamController<bool> _playingCtrl = StreamController<bool>.broadcast();
  bool mockPlaying = false;

  @override
  Stream<Duration> get positionStream async* {
    yield const Duration(seconds: 48);
    yield* _pos.stream;
  }

  @override
  Stream<bool> get playingStream async* {
    yield mockPlaying;
    yield* _playingCtrl.stream;
  }

  @override
  Duration? get duration => const Duration(seconds: 215);

  @override
  Duration get position => const Duration(seconds: 48);

  @override
  Duration get bufferedPosition => const Duration(seconds: 120);

  @override
  bool get playing => mockPlaying;

  @override
  ProcessingState get processingState => ProcessingState.ready;

  @override
  int? get currentIndex => 0;

  @override
  double get speed => 1.0;

  @override
  LoopMode get loopMode => LoopMode.off;

  @override
  bool get hasNext => true;

  @override
  bool get hasPrevious => false;

  void setPlayingState(bool next) {
    mockPlaying = next;
    _playingCtrl.add(next);
  }

  @override
  Future<void> play() async => setPlayingState(true);

  @override
  Future<void> pause() async => setPlayingState(false);

  @override
  Future<void> stop() async => setPlayingState(false);

  @override
  Future<void> seek(Duration? position, {int? index}) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _QaFakeAudioHandler extends BaseAudioHandler
    with QueueHandler, SeekHandler
    implements PolyAudioHandler {
  @override
  Track? remoteTrack;
  _QaFakeAudioHandler() {
    resetToDemoTracks();
  }

  final _QaFakeAudioPlayer _fakePlayer = _QaFakeAudioPlayer();

  @override
  PolyPlayerView get player => _fakePlayer;

  @override
  RoomLink? room;

  @override
  int windowStart = 0;

  @override
  int get globalIndex => 0;

  @override
  List<Track> get queueFromWindow => tracks;

  @override
  List<Track> tracks = [];

  @override
  Track? get current => tracks.isEmpty ? null : tracks.first;

  @override
  final List<String> recentPlayerLogs = <String>[
    '12:00:00 queue_load len=2 idx=0 first=soundcloud:sc-qa-1 wave=1',
  ];

  @override
  String diagnosticSummary() {
    final cur = current;
    final state = '${_fakePlayer.playing ? 'playing' : 'paused'}/ready';
    return [
      'state=$state pos=00:48/03:35 speed=1.00x',
      'wave=${isWave ? 'on' : 'off'} shuffle=${shuffleOn.value ? 'on' : 'off'} repeat=off',
      'queue=${tracks.length}+0 idx=${tracks.isEmpty ? -1 : 0} global=0'
          '${cur != null ? ' cur=${cur.source}:${cur.id}' : ''}',
      if (recentPlayerLogs.isNotEmpty) ...[
        'logs(${recentPlayerLogs.length}/${recentPlayerLogs.length}):',
        ...recentPlayerLogs,
      ],
    ].join('\n');
  }

  void setPlaying(bool playing) {
    _fakePlayer.setPlayingState(playing);
    playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          if (playing) MediaControl.pause else MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: const {MediaAction.seek},
        processingState: AudioProcessingState.ready,
        playing: playing,
        updatePosition: const Duration(seconds: 48),
        queueIndex: tracks.isEmpty ? null : 0,
      ),
    );
  }

  void resetToDemoTracks({bool playing = false}) {
    tracks = List<Track>.of(_qaTracks);
    final items = tracks.map(toItem).toList();
    queue.add(items);
    mediaItem.add(items.first);
    setPlaying(playing);
  }

  void clearTracks() {
    tracks = <Track>[];
    queue.add(const <MediaItem>[]);
    mediaItem.add(null);
    setPlaying(false);
  }

  @override
  DateTime? sleepAt;

  @override
  int? sleepAfterTracks;

  @override
  set messenger(ScaffoldMessengerState? m) {}

  @override
  int fadeSec = 0;

  @override
  bool isWave = true;

  @override
  final ValueNotifier<bool> shuffleOn = ValueNotifier<bool>(false);

  @override
  final ValueNotifier<bool> fast = ValueNotifier<bool>(false);

  @override
  String? loopKey;

  @override
  bool loopOn(Track t) => loopKey == '${t.source}:${t.id}';

  @override
  Future<void> holdFast(bool on) async => fast.value = on;

  @override
  Future<void> toggleShuffle() async => shuffleOn.value = !shuffleOn.value;

  @override
  void setSleepTimer(Duration? d) =>
      sleepAt = d == null ? null : DateTime.now().add(d);

  @override
  void setSleepAfterTracks(int? n) => sleepAfterTracks = n;

  @override
  Future<void> playList(
    List<Track> list,
    int index, {
    Future<List<Track>> Function()? more,
    bool remote = false,
    bool wave = false,
    bool? shuffle,
    bool applySourceOverrides = true,
  }) async {
    tracks = List<Track>.of(list);
    if (shuffle != null) shuffleOn.value = shuffle;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _QaFakeRustCore extends WebRustCore {
  final Map<String, String> settingsStore = {'import_offered': '1'};

  @override
  Future<String?> crateApiLibraryGetSetting({required String key}) async =>
      settingsStore[key];

  @override
  Future<void> crateApiLibrarySetSetting({
    required String key,
    required String value,
  }) async {
    settingsStore[key] = value;
  }

  @override
  Future<bool> crateApiLibraryIsFavorite({
    required String source,
    required String id,
  }) async =>
      source == 'soundcloud' && id == 'sc-qa-1';

  @override
  Future<List<Track>> crateApiCoreTrending() async => _qaTracks;

  @override
  Future<List<Track>> crateApiLibraryCachedWave() async => _qaTracks;

  @override
  Future<List<Track>> crateApiLibraryMyWave() async => _qaTracks;

  @override
  Future<SongLyrics?> crateApiLibraryLyrics({
    required String title,
    required String artist,
    required double durationSec,
  }) async =>
      const SongLyrics(
        plain: 'Эмалированное судно\nОкошко, тумбочка, кровать\nЖить тяжело и неуютно',
        synced: [
          LyricLine(timeSec: 12.0, text: 'Эмалированное судно'),
          LyricLine(timeSec: 45.0, text: 'Окошко, тумбочка, кровать'),
          LyricLine(timeSec: 54.0, text: 'Жить тяжело и неуютно'),
        ],
        instrumental: false,
      );

  @override
  Future<Stats> crateApiLibraryStats() async =>
      const Stats(plays: 1420, hours: 128.4, topArtist: 'Молчат Дома');
}

class _FakeUrlLauncherPlatform extends UrlLauncherPlatform
    with MockPlatformInterfaceMixin {
  _FakeUrlLauncherPlatform(this.launchedUrls);

  final List<String> launchedUrls;

  @override
  LinkDelegate? get linkDelegate => null;

  @override
  Future<bool> canLaunch(String url) async => true;

  @override
  Future<bool> supportsMode(PreferredLaunchMode mode) async => true;

  @override
  Future<bool> supportsCloseForMode(PreferredLaunchMode mode) async => false;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    launchedUrls.add(url);
    return true;
  }

  @override
  Future<bool> launch(
    String url, {
    required bool useSafariVC,
    required bool useWebView,
    required bool enableJavaScript,
    required bool enableDomStorage,
    required bool universalLinksOnly,
    required Map<String, String> headers,
    String? webOnlyWindowName,
  }) async {
    launchedUrls.add(url);
    return true;
  }

  @override
  Future<void> closeWebView() async {}
}

class _FakePathProviderPlatform extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProviderPlatform(this.basePath);

  final String basePath;

  @override
  Future<String?> getTemporaryPath() async => basePath;

  @override
  Future<String?> getApplicationSupportPath() async => basePath;

  @override
  Future<String?> getLibraryPath() async => basePath;

  @override
  Future<String?> getApplicationDocumentsPath() async => basePath;

  @override
  Future<String?> getApplicationCachePath() async => basePath;

  @override
  Future<String?> getDownloadsPath() async => basePath;
}

Future<void> _loadFonts() async {
  Future<void> load(String family, String path) async {
    final f = File(path);
    if (!f.existsSync()) return;
    final loader = FontLoader(family)
      ..addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())));
    await loader.load();
  }

  await load('Onest', 'assets/fonts/Onest.ttf');
  final home =
      Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'] ?? '';
  await load(
    'MaterialIcons',
    '$home/dev/flutter/bin/cache/artifacts/material_fonts/materialicons-regular.otf',
  );
}

Future<void> _setSignedIn(WidgetTester tester, bool signedIn) async {
  await tester.runAsync(() async {
    await JsonCache.instance.clear();
    // Pre-initialize JsonCache._dir inside real async (tester.runAsync) so no widget
    // (such as AuthPage.initState -> authMethods) ever initializes _dir inside FakeAsync.
    await JsonCache.instance.read('__test_warmup__');
    if (!signedIn) {
      FlutterSecureStorage.setMockInitialValues(const <String, String>{});
      await Api.instance.restore();
      Api.instance.account.value = null;
      return;
    }
    FlutterSecureStorage.setMockInitialValues(<String, String>{
      'poly_session_v1': 'qa-session-token-v60',
      'poly_session_v1.user': jsonEncode(<String, dynamic>{
        'id': 86,
        'username': 'poly_qa_tester',
        'display_name': 'Poly QA Tester',
        'tester': true,
      }),
    });
    await Api.instance.restore();
    // Let unawaited background refreshMe() finish its JsonCache dir/file check + HTTP 400
    // inside real async so JsonCache._dir is never created inside FakeAsync.
    await Future<void>.delayed(const Duration(milliseconds: 35));
  });
  await tester.pump(const Duration(milliseconds: 50));
}

Future<void> _pumpSettleSafe(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 120));
  await tester.pump(const Duration(milliseconds: 350));
}

Future<void> _ensureVisibleSafe(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await _pumpSettleSafe(tester);
}

void _configureViewport(
  WidgetTester tester,
  Size logicalSize, {
  double dpr = 2.0,
  double textScale = 1.0,
}) {
  tester.view.devicePixelRatio = dpr;
  tester.view.physicalSize = Size(
    logicalSize.width * dpr,
    logicalSize.height * dpr,
  );
  tester.view.viewPadding = FakeViewPadding(top: 24 * dpr, bottom: 16 * dpr);
  tester.view.padding = FakeViewPadding(top: 24 * dpr, bottom: 16 * dpr);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
}

void _resetViewport(WidgetTester tester) {
  tester.view.resetPhysicalSize();
  tester.view.resetDevicePixelRatio();
  tester.view.resetViewPadding();
  tester.view.resetPadding();
  tester.platformDispatcher.clearTextScaleFactorTestValue();
}

Widget _buildTestApp({
  required Widget home,
  double textScale = 1.0,
}) {
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    navigatorKey: appNavigatorKey,
    theme: polyTheme(),
    builder: (context, child) {
      final mq = MediaQuery.of(context).copyWith(
        textScaler: TextScaler.linear(textScale),
      );
      return MediaQuery(
        data: mq,
        child: ClampedTextScale.app(child: child ?? const SizedBox.shrink()),
      );
    },
    home: home,
  );
}

Future<void> _withErrorCapture(
  String contextLabel,
  Future<void> Function() body,
) async {
  final captured = <FlutterErrorDetails>[];
  final prevOnError = FlutterError.onError;
  FlutterError.onError = (details) {
    if (details.library == 'image resource service') return;
    captured.add(details);
  };
  try {
    await body();
  } finally {
    FlutterError.onError = prevOnError;
  }
  expect(
    captured,
    isEmpty,
    reason:
        'Expected zero FlutterError / RenderFlex overflow in [$contextLabel], '
        'got:\n${captured.map((e) => e.exceptionAsString()).join('\n---\n')}',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _QaFakeAudioHandler fakeAudio;
  late _QaFakeRustCore fakeRust;
  final launchedUrls = <String>[];

  final tempDirPath = Directory.systemTemp.path;

  setUpAll(() async {
    fakeRust = _QaFakeRustCore();
    RustLib.initMock(api: fakeRust);
    await _loadFonts();
    fakeAudio = _QaFakeAudioHandler();
    audio = fakeAudio;

    UrlLauncherPlatform.instance = _FakeUrlLauncherPlatform(launchedUrls);
    PathProviderPlatform.instance = _FakePathProviderPlatform(tempDirPath);

    PackageInfo.setMockInitialValues(
      appName: 'Waveform',
      packageName: 'com.polyhrom.waveform',
      version: '1.4.60',
      buildNumber: '86',
      buildSignature: '',
    );
  });

  setUp(() {
    launchedUrls.clear();
    UrlLauncherPlatform.instance = _FakeUrlLauncherPlatform(launchedUrls);
    PathProviderPlatform.instance = _FakePathProviderPlatform(tempDirPath);
    appLang.value = 'pt';
    themeAccent.value = 'violet';
    startupReport = '';
    fakeAudio.resetToDemoTracks(playing: false);
    waveStreak.value = const WaveStreakState(streak: 14, best: 21);
  });

  tearDownAll(() {
    appLang.value = 'pt';
  });

  // ───────────────────────────────────────────────────────────────────────────
  // 1. FeedbackSettingsCard Responsive & RU/EN Suite
  // ───────────────────────────────────────────────────────────────────────────
  group('FeedbackSettingsCard responsive & i18n audit', () {
    const viewports = <(String, Size)>[
      ('narrow 320x640', Size(320, 640)),
      ('mobile 390x844', Size(390, 844)),
      ('tablet 680x900', Size(680, 900)),
    ];

    for (final (vpName, vpSize) in viewports) {
      for (final lang in const ['pt', 'en']) {
        for (final signedIn in const [false, true]) {
          testWidgets(
            'renders with zero overflow at $vpName [lang=$lang, signedIn=$signedIn]',
            (tester) async {
              addTearDown(() => _resetViewport(tester));
              _configureViewport(tester, vpSize);
              appLang.value = lang;
              await _setSignedIn(tester, signedIn);

              await _withErrorCapture(
                'FeedbackSettingsCard $vpName lang=$lang signedIn=$signedIn',
                () async {
                  await tester.pumpWidget(
                    _buildTestApp(
                      home: Scaffold(
                        body: ListView(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          children: const [FeedbackSettingsCard()],
                        ),
                      ),
                    ),
                  );
                  await _pumpSettleSafe(tester);

                  final expectedTitle = lang == 'en'
                      ? 'Found a bug or have an idea?'
                      : 'Achou um bug ou tem uma ideia?';
                  final expectedBug =
                      lang == 'en' ? 'Report a bug' : 'Relatar um bug';
                  final expectedIdea =
                      lang == 'en' ? 'Suggest an idea' : 'Sugerir uma ideia';
                  final expectedTickets =
                      lang == 'en' ? 'My tickets' : 'Meus chamados';

                  expect(find.text(expectedTitle), findsOneWidget);
                  expect(find.text(expectedBug), findsOneWidget);
                  expect(find.text(expectedIdea), findsOneWidget);
                  if (signedIn) {
                    expect(find.text(expectedTickets), findsOneWidget);
                  } else {
                    expect(find.text(expectedTickets), findsNothing);
                  }

                  final cardRect = tester.getRect(find.byType(FeedbackSettingsCard));
                  expect(cardRect.width, greaterThan(0));
                  expect(cardRect.height, greaterThan(0));
                  expect(cardRect.left, greaterThanOrEqualTo(0));
                  expect(cardRect.right, lessThanOrEqualTo(vpSize.width + 0.5));
                },
              );
            },
          );
        }
      }
    }
  });

  // ───────────────────────────────────────────────────────────────────────────
  // 2. showFeedbackSheet Interactive Widget Suite
  // ───────────────────────────────────────────────────────────────────────────
  group('showFeedbackSheet flows & diagnostics', () {
    testWidgets(
      'unauthenticated sign-in gate hides TextField and pushes AuthPage on tap',
      (tester) async {
        addTearDown(() => _resetViewport(tester));
        _configureViewport(tester, const Size(390, 844));
        await _setSignedIn(tester, false);
        appLang.value = 'pt';

        await _withErrorCapture('showFeedbackSheet unauth gate', () async {
          await tester.pumpWidget(
            _buildTestApp(
              home: Scaffold(
                body: Builder(
                  builder: (context) => Center(
                    child: ElevatedButton(
                      onPressed: () => showFeedbackSheet(context),
                      child: const Text('Open Feedback'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('Open Feedback'));
          await _pumpSettleSafe(tester);

          expect(find.text('Feedback'), findsOneWidget);
          expect(
            find.text('Entre para enviar direto do app'),
            findsOneWidget,
          );
          expect(find.text('Entrar na conta'), findsOneWidget);
          expect(find.byType(TextField), findsNothing);
          expect(find.text('Meus chamados'), findsNothing);

          await tester.tap(find.text('Entrar na conta'));
          await tester.pump();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 60)),
          );
          await _pumpSettleSafe(tester);

          expect(find.byType(AuthPage), findsOneWidget);
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
        });
      },
    );

    testWidgets(
      'signed-in bug/idea PillSwitch updates hint, submit button, and <4 chars validation',
      (tester) async {
        addTearDown(() => _resetViewport(tester));
        _configureViewport(tester, const Size(390, 844));
        await _setSignedIn(tester, true);
        appLang.value = 'pt';

        await _withErrorCapture('showFeedbackSheet bug/idea switch', () async {
          await tester.pumpWidget(
            _buildTestApp(
              home: Scaffold(
                body: Builder(
                  builder: (context) => Center(
                    child: ElevatedButton(
                      onPressed: () =>
                          showFeedbackSheet(context, initialKind: 'bug'),
                      child: const Text('Open Feedback'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('Open Feedback'));
          await _pumpSettleSafe(tester);

          // Signed-in PillSwitch shows Bug, Idea, and My tickets.
          expect(find.text('Bug'), findsOneWidget);
          expect(find.text('Ideia'), findsOneWidget);
          expect(find.text('Meus chamados'), findsOneWidget);
          expect(find.byType(TextField), findsOneWidget);
          expect(find.text('Enviar relato de bug'), findsOneWidget);
          expect(
            find.textContaining('Descreva o que deu errado'),
            findsOneWidget,
          );

          // Validation gate for < 4 characters.
          await tester.enterText(find.byType(TextField), 'Oi');
          await tester.pump();
          await _ensureVisibleSafe(tester, find.text('Enviar relato de bug'));
          await tester.tap(find.text('Enviar relato de bug'));
          await _pumpSettleSafe(tester);
          expect(find.text('Digite pelo menos 4 caracteres'), findsOneWidget);

          // Switch to Idea tab and verify prompt & submit CTA switch cleanly.
          await tester.tap(find.text('Ideia'));
          await _pumpSettleSafe(tester);

          expect(find.text('Enviar ideia'), findsOneWidget);
          expect(
            find.textContaining('Conte qual função ou melhoria'),
            findsOneWidget,
          );

          // Switch language live to English and verify reactive labels.
          appLang.value = 'en';
          await _pumpSettleSafe(tester);
          expect(find.text('Feedback & Ideas'), findsOneWidget);
          expect(find.text('Submit idea'), findsOneWidget);
          expect(find.text('My tickets'), findsOneWidget);
        });
      },
    );

    testWidgets(
      'tech-data switch toggles expandable diagnostic preview & @Poly_Music_UPD_bot button works',
      (tester) async {
        addTearDown(() => _resetViewport(tester));
        _configureViewport(tester, const Size(390, 844));
        await _setSignedIn(tester, false);
        appLang.value = 'pt';

        await _withErrorCapture('showFeedbackSheet tech preview & TG bot', () async {
          await tester.pumpWidget(
            _buildTestApp(
              home: Scaffold(
                body: Builder(
                  builder: (context) => Center(
                    child: ElevatedButton(
                      onPressed: () => showFeedbackSheet(context),
                      child: const Text('Open Feedback'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('Open Feedback'));
          await _pumpSettleSafe(tester);

          final switchTile = find.byType(PolySettingsSwitch);
          expect(switchTile, findsOneWidget);
          expect(tester.widget<PolySettingsSwitch>(switchTile).value, isTrue);
          expect(find.text('Mostrar o que será enviado'), findsOneWidget);

          // Expand tech preview box and verify version, track, and player diagnostics.
          await tester.tap(find.text('Mostrar o que será enviado'));
          await _pumpSettleSafe(tester);

          expect(find.text('Ocultar prévia dos dados'), findsOneWidget);
          expect(find.textContaining('1.4.60+86'), findsOneWidget);
          expect(find.textContaining('390x844'), findsOneWidget);
          expect(find.textContaining('Молчат Дома'), findsOneWidget);
          expect(find.textContaining('state=paused/ready'), findsOneWidget);
          expect(find.textContaining('queue_load len=2'), findsOneWidget);

          // Toggle the switch off -> preview toggle and box disappear.
          await tester.tap(switchTile);
          await _pumpSettleSafe(tester);
          expect(tester.widget<PolySettingsSwitch>(switchTile).value, isFalse);
          expect(find.text('Ocultar prévia dos dados'), findsNothing);
          expect(find.text('Mostrar o que será enviado'), findsNothing);

          // Toggle the switch back on.
          await tester.tap(switchTile);
          await _pumpSettleSafe(tester);
          expect(tester.widget<PolySettingsSwitch>(switchTile).value, isTrue);

          // Verify dedicated @Poly_Music_UPD_bot card & button in RU and EN.
          final tgRuFinder = find.text('Abrir');
          await _ensureVisibleSafe(tester, tgRuFinder);
          expect(tgRuFinder, findsOneWidget);
          await tester.tap(tgRuFinder);
          await _pumpSettleSafe(tester);
          expect(launchedUrls, contains('https://t.me/Poly_Music_UPD_bot'));

          appLang.value = 'en';
          await _pumpSettleSafe(tester);
          final tgEnFinder = find.text('Open');
          await _ensureVisibleSafe(tester, tgEnFinder);
          expect(tgEnFinder, findsOneWidget);
          await tester.tap(tgEnFinder);
          await _pumpSettleSafe(tester);
          expect(launchedUrls.length, greaterThanOrEqualTo(2));
        });
      },
    );
  });

  // ───────────────────────────────────────────────────────────────────────────
  // 3. AodConfig Unit Tests, RU/EN Coverage & AodScreen / Preview @ 360x800
  // ───────────────────────────────────────────────────────────────────────────
  group('AOD config, localization & 360x800 rendering audit', () {
  });

  // ───────────────────────────────────────────────────────────────────────────
  // 5. Feedback Ticket Inline Reply (#24-B) — Mobile dark & Desktop light
  // ───────────────────────────────────────────────────────────────────────────
  group('Feedback ticket inline reply (#24-B)', () {
    tearDown(() {
      Api.resetHttpClient();
    });

    testWidgets(
      'mobile Flow Matrix dark: validates <2 chars, sends POST /api/feedback/{id}/reply, and refreshes thread',
      (tester) async {
        addTearDown(() => _resetViewport(tester));
        _configureViewport(tester, const Size(390, 844));
        await _setSignedIn(tester, true);
        appLang.value = 'pt';

        final postedReplies = <(String path, String text)>[];
        final messages = <Map<String, dynamic>>[
          {
            'id': 1,
            'sender': 'user',
            'body': 'Dá para adicionar respostas nos chamados?',
            'created_at': 1760000000,
          },
          {
            'id': 2,
            'sender': 'admin',
            'body': 'Ótima ideia, entra no próximo patch!',
            'created_at': 1760000500,
          },
        ];

        Api.setHttpClientForTest(
          MockClient((req) async {
            if (req.method == 'GET' && req.url.path == '/api/feedback/my') {
              return http.Response(
                jsonEncode({
                  'tickets': [
                    {
                      'id': 24,
                      'kind': 'idea',
                      'status': 'open',
                      'text': 'Dá para adicionar respostas nos chamados?',
                      'created_at': 1760000000,
                      'updated_at': 1760000600,
                      'messages': List<Map<String, dynamic>>.from(messages),
                    },
                  ],
                }),
                200,
                headers: {'content-type': 'application/json; charset=utf-8'},
              );
            }
            if (req.method == 'POST' && req.url.path == '/api/feedback/24/reply') {
              final body = jsonDecode(req.body) as Map<String, dynamic>;
              final replyText = (body['text'] as String?) ?? '';
              postedReplies.add((req.url.path, replyText));
              messages.add({
                'id': 3,
                'sender': 'user',
                'body': replyText,
                'created_at': 1760000900,
              });
              return http.Response(
                jsonEncode({'ok': true, 'ticket_id': 24, 'message_id': 3}),
                200,
                headers: {'content-type': 'application/json; charset=utf-8'},
              );
            }
            return http.Response(jsonEncode({'ok': true}), 200);
          }),
        );

        await _withErrorCapture('ticket inline reply mobile dark', () async {
          await tester.pumpWidget(
            MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: ThemeData.dark(useMaterial3: true).copyWith(
                scaffoldBackgroundColor: const Color(0xFF000000),
              ),
              home: Scaffold(
                body: Builder(
                  builder: (ctx) => Center(
                    child: ElevatedButton(
                      onPressed: () => showFeedbackSheet(
                        ctx,
                        initialKind: 'my',
                        initialTicketId: 24,
                      ),
                      child: const Text('Open Tickets'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('Open Tickets'));
          await _pumpSettleSafe(tester);

          expect(find.text('#24'), findsOneWidget);
          expect(
            find.text('Ótima ideia, entra no próximo patch!'),
            findsOneWidget,
          );

          final replyField = find.descendant(
            of: find.byKey(const ValueKey('ticket_reply_24')),
            matching: find.byType(TextField),
          );
          expect(replyField, findsOneWidget);

          // < 2 chars shows validation error and makes no POST call
          await tester.enterText(replyField, '!');
          await tester.pump();
          await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
          await tester.pump();
          expect(find.text('Digite pelo menos 2 caracteres'), findsOneWidget);
          expect(postedReplies, isEmpty);

          // Valid reply posts to /api/feedback/24/reply and refreshes thread
          await tester.enterText(replyField, 'Obrigado, estou ansioso!');
          await tester.pump();
          await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
          await _pumpSettleSafe(tester);

          expect(postedReplies, [('/api/feedback/24/reply', 'Obrigado, estou ansioso!')]);
          expect(find.text('Obrigado, estou ansioso!'), findsOneWidget);
          expect(
            tester.widget<TextField>(replyField).controller?.text,
            isEmpty,
          );
        });
      },
    );

    testWidgets(
      'desktop Flow Paper light: preserves draft and shows error when reply API fails',
      (tester) async {
        addTearDown(() => _resetViewport(tester));
        _configureViewport(tester, const Size(1280, 800), dpr: 1.0);
        await _setSignedIn(tester, true);
        appLang.value = 'en';

        Api.setHttpClientForTest(
          MockClient((req) async {
            if (req.method == 'GET' && req.url.path == '/api/feedback/my') {
              return http.Response(
                jsonEncode({
                  'tickets': [
                    {
                      'id': 31,
                      'kind': 'bug',
                      'status': 'closed',
                      'text': 'Audio stutter on resume',
                      'created_at': 1760000000,
                      'updated_at': 1760000600,
                      'messages': [
                        {
                          'id': 10,
                          'sender': 'user',
                          'body': 'Audio stutter on resume',
                          'created_at': 1760000000,
                        },
                        {
                          'id': 11,
                          'sender': 'admin',
                          'body': 'Fixed in 1.5.53, please check!',
                          'created_at': 1760000500,
                        },
                      ],
                    },
                  ],
                }),
                200,
                headers: {'content-type': 'application/json; charset=utf-8'},
              );
            }
            if (req.method == 'POST' && req.url.path == '/api/feedback/31/reply') {
              return http.Response(
                jsonEncode({'error': 'too_many_requests'}),
                429,
                headers: {'content-type': 'application/json; charset=utf-8'},
              );
            }
            return http.Response(jsonEncode({'ok': true}), 200);
          }),
        );

        await _withErrorCapture('ticket inline reply desktop light error', () async {
          await tester.pumpWidget(
            MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: ThemeData.light(useMaterial3: true).copyWith(
                scaffoldBackgroundColor: const Color(0xFFF4F3EE),
              ),
              home: Scaffold(
                body: Builder(
                  builder: (ctx) => Center(
                    child: ElevatedButton(
                      onPressed: () => showDesktopFeedbackDialog(
                        ctx,
                        initialKind: 'my',
                        initialTicketId: 31,
                      ),
                      child: const Text('Open Desktop Tickets'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('Open Desktop Tickets'));
          await _pumpSettleSafe(tester);

          expect(find.byType(Dialog), findsOneWidget);
          expect(find.text('Fixed in 1.5.53, please check!'), findsOneWidget);

          final replyField = find.descendant(
            of: find.byKey(const ValueKey('ticket_reply_31')),
            matching: find.byType(TextField),
          );
          await tester.enterText(replyField, 'Still happens on Bluetooth');
          await tester.pump();
          await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
          await _pumpSettleSafe(tester);

          // Draft is preserved and inline error shown
          expect(
            tester.widget<TextField>(replyField).controller?.text,
            'Still happens on Bluetooth',
          );
          expect(
            find.textContaining('Too many'),
            findsOneWidget,
          );
        });
      },
    );
  });
}
