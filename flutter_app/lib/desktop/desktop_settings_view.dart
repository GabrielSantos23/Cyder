import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import '../poly_liquid_loader.dart' show PolyLiquidLoader;
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../anim_settings.dart';
import '../api.dart';
import '../app_gradient.dart';
import '../art.dart';
import '../audio.dart';
import '../avatar.dart';
import '../color_pipette.dart';
import '../confirm_dialog.dart';
import '../downloads_page.dart';
import '../feedback_sheet.dart';
import '../flow_surface.dart' show FlowTextVeil;
import '../history.dart';
import '../i18n.dart';
import '../import_page.dart';
import '../library_page.dart' show playlistsVersion;
import '../lyric_hit.dart' show refetchAllLyrics;
import '../lyric_sources.dart';
import '../main.dart';
import '../music_folder.dart';
import '../notifications.dart';
import '../offline_manager.dart';
import '../poly_minimal_icons.dart';
import '../poly_settings_controls.dart';
import '../profile_model.dart';
import '../profile_page.dart';
import '../profile_theme_source_card.dart';
import '../settings_page.dart';
import '../smart_wave.dart';
import '../social.dart';
import '../wave_taste_picker.dart'
    show WaveFollowedArtistsPreview, showWaveTastePickerDialog;
import '../src/rust/api/core.dart';
import '../src/rust/api/library.dart';
import '../src/rust/api/win_audio.dart';
import '../theme.dart';
import '../year_review_data.dart';
import '../year_review_page.dart';
import 'desktop_dialogs.dart';
import 'desktop_hotkeys.dart';
import 'desktop_motion.dart';
import 'desktop_theme_tokens.dart';
import '../spotify_mode.dart';
import 'soloist.dart';
import 'updater.dart';
import 'win_platform_service.dart';

bool get _inWidgetTest =>
    WidgetsBinding.instance.runtimeType.toString().contains('Test');

PolyAudioHandler? _safeAudio() {
  try {
    return audio;
  } catch (_) {
    return null;
  }
}

const _accentNames = <String, String>{
  'violet': 'Violeta',
  'indigo': 'Índigo',
  'blue': 'Azul',
  'sky': 'Celeste',
  'teal': 'Turquesa',
  'green': 'Verde',
  'lime': 'Lima',
  'amber': 'Âmbar',
  'orange': 'Laranja',
  'crimson': 'Escarlate',
  'pink': 'Rosa',
  'magenta': 'Púrpura',
};

enum _InterfaceSubView { root, appearance, themeLibrary }

/// 1:1 `/desktop` M3 Dark Settings view (`V.settings`).
/// Normalizes desktop `stream_kbps` values to match mobile (`'0'`/`'160'`/`'64'`),
/// migrating legacy `'128'` to `'160'` so YouTube never drops to 48 kbps HE-AAC.
String normalizeDesktopStreamKbps(String? raw) => switch (raw?.trim()) {
      '160' || '128' => '160',
      '64' => '64',
      _ => '0',
    };

class DesktopSettingsView extends StatefulWidget {
  const DesktopSettingsView({super.key, required this.nav});

  final DesktopNavController nav;

  @override
  State<DesktopSettingsView> createState() => _DesktopSettingsViewState();
}

class _DesktopSettingsViewState extends State<DesktopSettingsView> {
  final ScrollController _scrollCtrl = ScrollController();
  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  bool _searchOpen = false;
  String _searchQuery = '';
  int _tab = 0;
  _InterfaceSubView _interfaceSubView = _InterfaceSubView.root;

  // Appearance / backdrop picks
  List<Track> _coverCandidates = const [];
  String? _pinnedArtUrl;
  bool _loadingCovers = false;
  bool _coversLoaded = false;

  // Wave & lazy tab load guards
  bool _waveRefreshed = false;
  bool _shakingWave = false;
  List<FollowedArtist> _waveFollowedArtists = const [];
  bool _playbackLoaded = false;
  bool _storageLoaded = false;
  bool _appVersionLoaded = false;
  bool _listenCountLoaded = false;

  // Playback settings
  String _streamKbps = '0';
  int _fadeSec = 0;
  bool _normLoudness = true;
  List<String> _wasapiDevices = const [];
  String? _selectedWasapiDevice;
  bool _loadingPlayback = false;

  // Storage & app info
  bool _loadingStorage = false;
  int _cacheCount = 0;
  double _cacheMb = 0;
  int _downloadsCount = 0;
  double _downloadsMb = 0;
  int _cacheLimitMb = 2048;
  int _listenCount = 0;
  int _searchCount = 0;
  String _versionLabel = 'Waveform Desktop';

  String get _outputDeviceLabel => tr('Dispositivo de saída (WASAPI)');

  @override
  void initState() {
    super.initState();
    _tab = widget.nav.settingsTab.clamp(0, 4);
    historyVersion.addListener(_onHistoryChanged);
    _loadInitial();
  }

  @override
  void dispose() {
    _scrollCtrl.dispose();
    _searchCtrl.dispose();
    _searchFocus.dispose();
    historyVersion.removeListener(_onHistoryChanged);
    super.dispose();
  }

  void _onHistoryChanged() {
    _listenCountLoaded = false;
    if (!_inWidgetTest && _tab == 4) {
      unawaited(_refreshListenCount());
    }
  }

  Future<void> _refreshListenCount() async {
    try {
      final hist = await listenHistory();
      _listenCountLoaded = true;
      if (mounted) setState(() => _listenCount = hist.length);
    } catch (_) {}
  }

  Future<void> _loadInitial() async {
    if (_inWidgetTest) {
      return;
    }
    _ensureTabLoaded(_tab);
  }

  void _ensureTabLoaded(int tab) {
    if (_inWidgetTest) return;
    if (!_appVersionLoaded) {
      _appVersionLoaded = true;
      unawaited(_loadAppVersion());
    }
    switch (tab) {
      case 0:
        if (!_coversLoaded) unawaited(_loadCoverCandidates());
      case 1:
        if (!_playbackLoaded) unawaited(_loadPlaybackState());
        if (!_storageLoaded) unawaited(_loadStorageState());
      case 2:
        if (!_waveRefreshed) {
          _waveRefreshed = true;
          unawaited(_safeRefreshWave());
          unawaited(_loadWaveFollowedArtists());
        }
      case 4:
        if (!_storageLoaded) unawaited(_loadStorageState());
      default:
        break;
    }
  }

  Future<void> _safeRefreshWave() async {
    try {
      await refreshWaveState();
    } catch (_) {}
  }

  Future<void> _loadWaveFollowedArtists() async {
    if (_inWidgetTest) return;
    try {
      final list = await followed();
      if (mounted) setState(() => _waveFollowedArtists = list);
    } catch (_) {}
  }

  Future<void> _openWaveTastePicker() async {
    await showWaveTastePickerDialog(context);
    if (mounted) unawaited(_loadWaveFollowedArtists());
  }

  Future<void> _onShakeWave() async {
    if (_shakingWave) return;
    tick();
    setState(() => _shakingWave = true);
    final gen = Api.instance.sessionGeneration;
    try {
      final ok = await shakeSmartWave();
      if (!mounted || Api.instance.sessionGeneration != gen) {
        return;
      }
      if (!ok) {
        _snack(tr('Não foi possível atualizar a onda — tente de novo'));
        return;
      }
      _rebuildWaveIfPlaying();
      _snack(tr('Onda agitada — escolhendo um fluxo novo'));
    } catch (_) {
      if (mounted && Api.instance.sessionGeneration == gen) {
        _snack(tr('Não foi possível atualizar a onda — tente de novo'));
      }
    } finally {
      if (mounted) setState(() => _shakingWave = false);
    }
  }

  Future<void> _loadCoverCandidates() async {
    if (_loadingCovers) return;
    _loadingCovers = true;
    try {
      final pinned = await resolvePinnedShowcaseArt();
      List<Track> favs = const [];
      try {
        favs = await favorites();
      } catch (_) {}
      List<(Track, DateTime)> hist = const [];
      try {
        hist = await listenHistory();
        _listenCountLoaded = true;
      } catch (_) {}
      final seen = <String>{};
      final items = <Track>[];
      for (final t in [...favs, for (final (ht, _) in hist) ht]) {
        final art = t.artwork;
        if (art != null && art.isNotEmpty && seen.add(art)) {
          items.add(t);
          if (items.length >= 16) break;
        }
      }
      _coversLoaded = true;
      if (!mounted) return;
      setState(() {
        _pinnedArtUrl = pinned;
        _coverCandidates = items;
        _listenCount = hist.length;
      });
    } catch (_) {
    } finally {
      _loadingCovers = false;
    }
  }

  Future<void> _loadPlaybackState() async {
    if (_loadingPlayback) return;
    _loadingPlayback = true;
    try {
      final kbps = await getSetting(key: 'stream_kbps');
      final fade = await getSetting(key: 'audio_fade');
      final norm = await getSetting(key: 'audio_norm_loudness');
      final wasapiSaved = await getSetting(key: 'win_audio_device');
      List<String> devices = const [];
      try {
          devices = await winAudioListDevices();
        } catch (_) {}
      _playbackLoaded = true;
      if (!mounted) return;
      setState(() {
        if (kbps != null && kbps.isNotEmpty) {
          _streamKbps = normalizeDesktopStreamKbps(kbps);
        }
        if (kbps == '128') {
          unawaited(
            setSetting(key: 'stream_kbps', value: '160').catchError((_) {}),
          );
          unawaited(setStreamQuality(maxKbps: 160).catchError((_) {}));
        }
        if (fade != null) {
          _fadeSec = int.tryParse(fade) ?? _fadeSec;
        } else {
          final a = _safeAudio();
          if (a != null) _fadeSec = a.fadeSec;
        }
        if (norm != null) {
          _normLoudness = norm != '0';
        } else {
          final a = _safeAudio();
          if (a != null) _normLoudness = a.normLoudness;
        }
        _wasapiDevices = devices;
        _selectedWasapiDevice =
            (wasapiSaved != null && wasapiSaved.isNotEmpty) ? wasapiSaved : null;
      });
    } catch (_) {
    } finally {
      _loadingPlayback = false;
    }
  }

  Future<void> _loadStorageState() async {
    if (_loadingStorage) return;
    if (mounted) setState(() => _loadingStorage = true);
    try {
      final (cCount, cMb) = await cacheSize();
      final (dCount, dMb) = await downloadsSize();
      final limStr = await getSetting(key: 'cache_limit_mb');
      final sh = await searchHistory();
      int nextListenCount = _listenCount;
      if (!_listenCountLoaded) {
        final lh = await listenHistory();
        nextListenCount = lh.length;
        _listenCountLoaded = true;
      }
      _storageLoaded = true;
      if (!mounted) return;
      setState(() {
        _cacheCount = cCount;
        _cacheMb = cMb;
        _downloadsCount = dCount;
        _downloadsMb = dMb;
        _cacheLimitMb = int.tryParse(limStr ?? '') ?? 2048;
        _searchCount = sh.length;
        _listenCount = nextListenCount;
      });
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loadingStorage = false);
    }
  }

  Future<void> _loadAppVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (!mounted) return;
      setState(() {
        _versionLabel = 'Waveform ${info.version} (${info.buildNumber})';
      });
    } catch (_) {}
  }

  Future<void> _checkForUpdate() async {
    _snack(tr('Verificando atualizações…'));
    final result = await checkForUpdate(manual: true);
    if (!mounted) return;
    if (result == UpdateCheck.available) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      return;
    }
    _snack(result == UpdateCheck.upToDate
        ? tr('O Waveform está atualizado')
        : tr('Não foi possível verificar atualizações'));
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(msg),
          behavior: SnackBarBehavior.floating,
          width: 360,
        ),
      );
  }

  void _setInterfaceSubView(_InterfaceSubView next) {
    if (_interfaceSubView == next) return;
    tick();
    setState(() => _interfaceSubView = next);
    if (_scrollCtrl.hasClients) {
      _scrollCtrl.jumpTo(0);
    }
  }

  Future<void> _saveAccent(String id) async {
    // Keep the active theme preset intact — recolor THIS theme instead of
    // discarding its surface architecture / plasma shader.
    themeAccent.value = id;
    try {
      await setSetting(key: 'ui_accent', value: id);
    } catch (_) {}
    if (!_inWidgetTest) {
      unawaited(syncAccentToProfileTheme(id));
    }
    tick();
  }

  Future<void> _resetPresetAccent() async {
    final active = activeThemePreset();
    if (active == null) return;
    themeAccent.value = active.accentHex;
    try {
      await setSetting(key: 'ui_accent', value: active.accentHex);
    } catch (_) {}
    if (!_inWidgetTest) {
      unawaited(syncAccentToProfileTheme(active.accentHex));
    }
    tick();
  }

  Future<void> _openCustomAccentDialog() async {
    final initial = resolveAccentColor(themeAccent.value);
    final res = await showDialog<Color>(
      context: context,
      builder: (_) => _DesktopColorPickerDialog(
        title: tr('Cor de destaque personalizada'),
        initialColor: initial,
      ),
    );
    if (res != null) {
      await _saveAccent(colorToHex(res));
    }
  }

  Future<void> _openCustomBgColorDialog() async {
    final g = appGradient.value;
    final initial = g.color ?? gradientColors.first;
    final res = await showDialog<Color>(
      context: context,
      builder: (_) => _DesktopColorPickerDialog(
        title: tr('Cor de fundo personalizada'),
        initialColor: initial,
      ),
    );
    if (res != null) {
      await saveAppGradient(g.copyWith(mode: 'color', color: res));
      tick();
    }
  }

  Future<void> _setGradientMode(String mode) async {
    final cur = appGradient.value;
    if (mode == 'off') {
      await saveAppGradient(cur.copyWith(mode: 'off'));
      tick();
      return;
    }
    if (mode == 'color') {
      await saveAppGradient(
        cur.copyWith(mode: 'color', color: cur.color ?? gradientColors.first),
      );
      tick();
      return;
    }
    var nextArt = cur.art;
    if (mode == 'pinned') {
      nextArt = _pinnedArtUrl ?? await resolvePinnedShowcaseArt() ?? nextArt;
    }
    if ((nextArt == null || !nextArt.startsWith('https://')) &&
        _coverCandidates.isNotEmpty) {
      for (final t in _coverCandidates) {
        if (t.artwork?.startsWith('https://') ?? false) {
          nextArt = t.artwork;
          break;
        }
      }
    }
    await saveAppGradient(cur.copyWith(mode: mode, art: nextArt));
    tick();
  }

  Future<void> _openKeybindsDialog() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => DesktopKeybindsDialog(
        onQuitApp: () async {
                Navigator.of(ctx).pop();
                await WinPlatformService.instance.quitApp();
              },
      ),
    );
  }

  Future<void> _openWaveBansDialog() async {
    await showDialog<void>(
      context: context,
      builder: (_) => const _DesktopWaveBansDialog(),
    );
  }

  Future<void> _openWasapiDialog() async {
    final dialogTitle = _outputDeviceLabel;
    await _loadPlaybackState();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (_) => _DesktopWasapiDialog(
        title: dialogTitle,
        devices: _wasapiDevices,
        selectedName: _selectedWasapiDevice,
        onSelect: (name) async {
          try {
            await winAudioSetDevice(name: name);
            await setSetting(key: 'win_audio_device', value: name ?? '');
            if (!mounted) return;
            setState(() => _selectedWasapiDevice = name);
            _snack(
              '${tr('Saída de áudio')}: ${name ?? tr('Padrão do sistema')}',
            );
          } catch (e) {
            _snack('${tr('Erro')}: $e');
          }
        },
      ),
    );
  }

  Future<void> _openPrivacyDialog() async {
    await showDialog<void>(
      context: context,
      builder: (_) => const _DesktopPrivacyDialog(),
    );
  }

  Future<void> _openFriendsDialog() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => _DesktopFriendsDialog(
        onOpenUser: (handle) {
          Navigator.of(ctx).pop();
          widget.nav.openUserProfileView(handle);
        },
      ),
    );
  }

  Future<void> _clearCacheConfirmed() async {
    final ok = await showPolyConfirmDialog(
      context,
      title: tr('Limpar o cache de áudio?'),
      message: tr('Os trechos de faixas salvos serão excluídos.'),
      yesLabel: tr('Limpar'),
      isDanger: true,
    );
    if (!ok) return;
    try {
      await clearCache();
      await _loadStorageState();
      _snack(tr('Cache limpo'));
    } catch (e) {
      _snack('${tr('Erro')}: $e');
    }
  }

  Future<void> _clearDownloadsConfirmed() async {
    final ok = await showPolyConfirmDialog(
      context,
      title: tr('Excluir todas as faixas baixadas?'),
      message: tr('As cópias offline das faixas serão excluídas do disco.'),
      yesLabel: tr('Excluir'),
      isDanger: true,
    );
    if (!ok) return;
    try {
      await clearDownloads();
      await clearOfflineIndex();
      await clearMusicFolder();
      await setSetting(key: 'flutter_downloads_v1', value: '');
      OfflineManager.instance.resetForAccountSwitch();
      await _loadStorageState();
      _snack(tr('Faixas baixadas excluídas'));
    } catch (e) {
      _snack('${tr('Erro')}: $e');
    }
  }

  Future<void> _clearListenHistoryConfirmed() async {
    final ok = await showPolyConfirmDialog(
      context,
      title: tr('Limpar o histórico de reprodução?'),
      message: tr('A lista local de faixas ouvidas recentemente será apagada.'),
      yesLabel: tr('Limpar'),
      isDanger: true,
    );
    if (!ok) return;
    try {
      await clearHistory();
      if (mounted) setState(() => _listenCount = 0);
      _snack(tr('Histórico de reprodução apagado'));
    } catch (e) {
      _snack('${tr('Erro')}: $e');
    }
  }

  Future<void> _clearSearchHistoryConfirmed() async {
    final ok = await showPolyConfirmDialog(
      context,
      title: tr('Limpar o histórico de busca?'),
      message: tr('Todas as buscas recentes serão excluídas.'),
      yesLabel: tr('Limpar'),
      isDanger: true,
    );
    if (!ok) return;
    try {
      final list = await searchHistory();
      for (final q in list) {
        await forgetSearch(query: q);
      }
      await _loadStorageState();
      _snack(tr('Histórico de busca apagado'));
    } catch (e) {
      _snack('${tr('Erro')}: $e');
    }
  }

  void _rebuildWaveIfPlaying() {
    final a = _safeAudio();
    if (a != null && a.isWave) {
      unawaited(a.rebuildWaveQueue(smartWave).catchError((_) {}));
    }
  }

  void _applyQuickPreset(String presetId) {
    final p = presetById(presetId);
    if (p == null) return;
    tick();
    themePreset.value = p.id;
    themeAccent.value = p.accentHex;
    if (p.id == flowDarkPresetId || p.id == flowLightPresetId) {
      if (appGradient.value.mode != 'off' || appGradient.value.vivid) {
        unawaited(
          saveAppGradient(
            appGradient.value.copyWith(mode: 'off', vivid: false),
          ),
        );
      }
    }
    if (!_inWidgetTest) {
      unawaited(setSetting(key: 'ui_theme_preset', value: p.id));
      unawaited(setSetting(key: 'ui_accent', value: p.accentHex));
      unawaited(syncAccentToProfileTheme(p.accentHex));
    }
  }

  void _openSettingsSearch() {
    tick();
    if (!_searchOpen) {
      setState(() => _searchOpen = true);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocus.requestFocus();
    });
  }

  void _closeSettingsSearch() {
    if (!_searchOpen && _searchQuery.isEmpty) return;
    tick();
    _searchCtrl.clear();
    _searchFocus.unfocus();
    setState(() {
      _searchOpen = false;
      _searchQuery = '';
    });
  }

  List<_SettingsSearchItem> _buildSettingsSearchIndex() {
    return [
      _SettingsSearchItem(
        title: tr('Tema'),
        subtitle: tr('OLED escuro, papel claro e estilo da interface'),
        tab: 0,
        tabLabel: tr('Aparência'),
        icon: PolyIconKind.palette,
        keywords: 'tema escuro claro dark light oled papel aparência visual design',
      ),
      _SettingsSearchItem(
        title: tr('Estilo da barra de progresso'),
        subtitle: tr('Barra, Onda, Carrinho, Patinho, Nyan, Espaço'),
        tab: 0,
        tabLabel: tr('Aparência'),
        icon: PolyIconKind.pbLine,
        keywords: 'barra de progresso onda carrinho patinho nyan espaço controle player',
      ),
      _SettingsSearchItem(
        title: tr('Neve de Ano-Novo'),
        subtitle: tr('Neve suave sobre a interface'),
        tab: 0,
        tabLabel: tr('Aparência'),
        icon: PolyIconKind.snow,
        keywords: 'neve nevasca inverno natal ano novo efeitos caindo',
      ),
      _SettingsSearchItem(
        title: tr('Qualidade das animações'),
        subtitle: tr('Fluidas, simplificadas ou desligadas'),
        tab: 0,
        tabLabel: tr('Aparência'),
        icon: PolyIconKind.flame,
        keywords: 'animações fluidez desempenho fps travamentos simplificadas',
      ),
      _SettingsSearchItem(
        title: tr('Pausar animações'),
        subtitle: tr('Quando parar os gráficos de fundo'),
        tab: 0,
        tabLabel: tr('Aparência'),
        icon: PolyIconKind.windowPause,
        keywords: 'pausa minimizado fundo foco inativo economia bateria cpu gpu',
      ),
      _SettingsSearchItem(
        title: tr('Escala da interface'),
        subtitle: tr('Tamanho dos elementos e do texto na tela do PC'),
        tab: 0,
        tabLabel: tr('Aparência'),
        icon: PolyIconKind.zoom,
        keywords: 'escala zoom tamanho fonte tela maior menor',
      ),
      _SettingsSearchItem(
        title: tr('Idioma da interface'),
        subtitle: tr('Português ou English'),
        tab: 0,
        tabLabel: tr('Aparência'),
        icon: PolyIconKind.globe,
        keywords: 'idioma language português english tradução localização',
      ),
      if (!isFlowSurfacePreset())
        _SettingsSearchItem(
          title: tr('Cores e fundo'),
          subtitle: tr('Cor de destaque, capa e gradiente do fundo'),
          tab: 0,
          tabLabel: tr('Aparência'),
          icon: PolyIconKind.palette,
          subView: _InterfaceSubView.appearance,
          keywords: 'cor destaque fundo gradiente capa vidro paleta redefinir',
        ),
      _SettingsSearchItem(
        title: tr('Biblioteca de temas'),
        subtitle: tr('Predefinições Flow Surface e Lava Glass'),
        tab: 0,
        tabLabel: tr('Aparência'),
        icon: PolyIconKind.palette,
        subView: _InterfaceSubView.themeLibrary,
        keywords: 'predefinições temas biblioteca flow lava glass',
      ),
      _SettingsSearchItem(
        title: tr('Atalhos de teclado e bandeja'),
        subtitle: tr('Teclas de mídia globais e minimizar para a bandeja'),
        tab: 0,
        tabLabel: tr('Aparência'),
        icon: PolyIconKind.keyboard,
        keywords: 'teclas atalhos shortcuts controle mídia bandeja fechar janela',
      ),
      _SettingsSearchItem(
        title: tr('Equalizador'),
        subtitle: tr('Predefinições e bandas de 100 Hz, 1 kHz e 8 kHz para o som'),
        tab: 1,
        tabLabel: tr('Som'),
        icon: PolyIconKind.eq,
        keywords: 'equalizador eq graves voz rock eletrônica frequências som',
      ),
      _SettingsSearchItem(
        title: _outputDeviceLabel,
        subtitle: tr('Escolher fones ou caixas para a saída de áudio'),
        tab: 1,
        tabLabel: tr('Som'),
        icon: PolyIconKind.speaker,
        keywords: 'dispositivo wasapi fones caixas saída alto-falantes som',
      ),
      _SettingsSearchItem(
        title: tr('Qualidade do som'),
        subtitle: appLang.value == 'en'
            ? 'High, 160 or 64 kbps'
            : 'Alta, 160 ou 64 kbit/s',
        tab: 1,
        tabLabel: tr('Som'),
        icon: PolyIconKind.quality,
        keywords: 'qualidade bitrate kbps tráfego internet som áudio',
      ),
      _SettingsSearchItem(
        title: tr('Transição suave'),
        subtitle: tr('Crossfade entre faixas, sem pausas'),
        tab: 1,
        tabLabel: tr('Som'),
        icon: PolyIconKind.crossfade,
        keywords: 'crossfade transição segundos mistura faixas som',
      ),
      _SettingsSearchItem(
        title: tr('Nivelar o volume'),
        subtitle: tr('Mesmo nível de som entre as faixas'),
        tab: 1,
        tabLabel: tr('Som'),
        icon: PolyIconKind.normalize,
        keywords: 'volume normalização loudness baixo alto som nivelar',
      ),
      _SettingsSearchItem(
        title: tr('Usar o Spotify Soloist'),
        subtitle: tr('Tocar as faixas do Spotify pela sua conta Premium'),
        tab: 1,
        tabLabel: tr('Som'),
        icon: PolyIconKind.speaker,
        keywords: 'spotify soloist premium connect chave api som conta login playlists',
      ),
      _SettingsSearchItem(
        title: tr('Fontes das letras'),
        subtitle: tr('De onde vêm as letras e em que ordem'),
        tab: 1,
        tabLabel: tr('Som'),
        icon: PolyIconKind.lyrics,
        keywords: 'letras lyrics karaokê sílaba palavra provedor fonte ordem unison lrclib netease qq',
      ),
      _SettingsSearchItem(
        title: tr('Timer de sono'),
        subtitle: tr('Pausa automática da reprodução'),
        tab: 1,
        tabLabel: tr('Som'),
        icon: PolyIconKind.moon,
        keywords: 'timer sono sleep desligar minutos parar',
      ),
      _SettingsSearchItem(
        title: tr('Configurações da Minha Onda'),
        subtitle: tr('Humor, estilo e aprendizado das recomendações'),
        tab: 2,
        tabLabel: tr('Minha Onda'),
        icon: PolyIconKind.wave,
        keywords: 'minha onda recomendações gosto humor algoritmo',
      ),
      _SettingsSearchItem(
        title: tr('Faixas e artistas ocultos'),
        subtitle: tr('Lista «Não sugerir» da Minha Onda'),
        tab: 2,
        tabLabel: tr('Minha Onda'),
        icon: PolyIconKind.eyeOff,
        keywords: 'não sugerir lista negra ocultos ban bloquear artistas onda',
      ),
      _SettingsSearchItem(
        title: tr('Modo anônimo'),
        subtitle: tr('Não salvar o histórico nem mostrar o status aos amigos'),
        tab: 3,
        tabLabel: tr('Privacidade'),
        icon: PolyIconKind.shield,
        keywords: 'anônimo privacidade ocultar status amigos não salvar',
      ),
      _SettingsSearchItem(
        title: tr('Notificações e conta'),
        subtitle: tr('Sessões ativas, segurança e avisos'),
        tab: 3,
        tabLabel: tr('Privacidade'),
        icon: PolyIconKind.bell,
        keywords: 'notificações conta perfil senha e-mail telegram sair sessões',
      ),
      _SettingsSearchItem(
        title: tr('Cache e limite de memória'),
        subtitle: tr('Quanto espaço em disco o cache de faixas ocupa'),
        tab: 4,
        tabLabel: tr('Dados e sistema'),
        icon: PolyIconKind.cache,
        keywords: 'cache memória espaço disco limpar gigabytes armazenamento',
      ),
      _SettingsSearchItem(
        title: tr('Músicas baixadas e pasta'),
        subtitle: tr('Faixas offline e músicas locais do PC'),
        tab: 4,
        tabLabel: tr('Dados e sistema'),
        icon: PolyIconKind.database,
        keywords: 'baixadas offline downloads pasta arquivos locais mp3',
      ),
      _SettingsSearchItem(
        title: tr('Download automático'),
        subtitle: tr('Baixar automaticamente as faixas das Curtidas e das playlists'),
        tab: 4,
        tabLabel: tr('Dados e sistema'),
        icon: PolyIconKind.download,
        keywords: 'download automático offline curtidas playlists wifi baixar',
      ),
      _SettingsSearchItem(
        title: tr('Transferir música'),
        subtitle: tr('Importar playlists do VK, Yandex, Spotify, YouTube'),
        tab: 4,
        tabLabel: tr('Dados e sistema'),
        icon: PolyIconKind.importIcon,
        openImportDialog: true,
        keywords: 'transferir importar vk yandex spotify youtube soundcloud playlists',
      ),
      _SettingsSearchItem(
        title: tr('Histórico de reprodução e de busca'),
        subtitle: tr('Ver e limpar o histórico local'),
        tab: 4,
        tabLabel: tr('Dados e sistema'),
        icon: PolyIconKind.clock,
        keywords: 'histórico limpar busca estatísticas reproduções',
      ),
      _SettingsSearchItem(
        title: tr('Feedback e suporte'),
        subtitle: tr('Relatar um bug, sugerir uma ideia ou abrir seus chamados'),
        tab: 4,
        tabLabel: tr('Dados e sistema'),
        icon: PolyIconKind.feedback,
        keywords: 'suporte feedback bug ideia ajuda relatar opinião',
      ),
    ];
  }

  void _activateSearchItem(_SettingsSearchItem item) {
    tick();
    _searchCtrl.clear();
    _searchFocus.unfocus();
    setState(() {
      _searchOpen = false;
      _searchQuery = '';
      _tab = item.tab;
      _interfaceSubView = item.subView ?? _InterfaceSubView.root;
    });
    widget.nav.settingsTab = item.tab;
    _ensureTabLoaded(item.tab);
    if (item.tab == 4 && _storageLoaded && !_inWidgetTest) {
      unawaited(_loadStorageState());
    }
    if (item.openImportDialog) {
      unawaited(openImport(context));
    } else if (_scrollCtrl.hasClients) {
      _scrollCtrl.jumpTo(0);
    }
  }

  Widget _highlightMatch(
    String text,
    String query, {
    required TextStyle baseStyle,
    required Color highlightBg,
    required Color highlightFg,
  }) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) {
      return Text(
        text,
        style: baseStyle,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      );
    }
    final lower = text.toLowerCase();
    final idx = lower.indexOf(q);
    if (idx < 0) {
      return Text(
        text,
        style: baseStyle,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      );
    }
    return Text.rich(
      TextSpan(
        style: baseStyle,
        children: [
          if (idx > 0) TextSpan(text: text.substring(0, idx)),
          TextSpan(
            text: text.substring(idx, idx + q.length),
            style: baseStyle.copyWith(
              color: highlightFg,
              backgroundColor: highlightBg,
              fontWeight: FontWeight.w700,
            ),
          ),
          if (idx + q.length < text.length)
            TextSpan(text: text.substring(idx + q.length)),
        ],
      ),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
  }

  Widget _buildSearchResults({
    required bool isDark,
    required Color ink,
    required Color ink2,
    required Color ink3,
    required Color hairline,
  }) {
    final q = _searchQuery.trim().toLowerCase();
    final tokens = q.split(RegExp(r'\s+')).where((s) => s.isNotEmpty).toList();
    final all = _buildSettingsSearchIndex();
    final matches = all.where((it) {
      final hay =
          '${it.title} ${it.subtitle} ${it.tabLabel} ${it.keywords}'.toLowerCase();
      return tokens.every((tok) => hay.contains(tok));
    }).toList();

    if (matches.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 42),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              PolyMinimalIcon(PolyIconKind.search, size: 26, color: ink3),
              const SizedBox(height: 10),
              Text(
                tr('Nada encontrado'),
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: ink2,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                tr('Tente outra palavra — por exemplo «neve», «som» ou «cache»'),
                style: TextStyle(fontSize: 12.2, color: ink3),
              ),
            ],
          ),
        ),
      );
    }

    final hlBg = ink.withValues(alpha: isDark ? 0.16 : 0.12);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text(
            '${tr('Encontrados').toUpperCase()}: ${matches.length}',
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.3,
              color: ink3,
            ),
          ),
        ),
        for (var i = 0; i < matches.length; i++) ...[
          if (i > 0) Container(height: 1, color: hairline),
          _SettingsSearchResultRow(
            item: matches[i],
            isDark: isDark,
            ink: ink,
            ink2: ink2,
            titleWidget: _highlightMatch(
              matches[i].title,
              q,
              baseStyle: TextStyle(
                fontSize: 13.8,
                fontWeight: FontWeight.w600,
                color: ink,
              ),
              highlightBg: hlBg,
              highlightFg: ink,
            ),
            subtitleWidget: _highlightMatch(
              matches[i].subtitle,
              q,
              baseStyle: TextStyle(fontSize: 12.2, color: ink2),
              highlightBg: hlBg,
              highlightFg: ink,
            ),
            onTap: () => _activateSearchItem(matches[i]),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final ink = isDark ? const Color(0xFFF6F6F8) : const Color(0xFF111214);
    final ink2 = ink.withValues(alpha: isDark ? 0.54 : 0.58);
    final ink3 = ink.withValues(alpha: isDark ? 0.34 : 0.40);
    final hairline = ink.withValues(alpha: isDark ? 0.09 : 0.11);

    final tabs = [
      (label: tr('Aparência'), icon: PolyIconKind.palette),
      (label: tr('Som'), icon: PolyIconKind.volume),
      (label: tr('Minha Onda'), icon: PolyIconKind.wave),
      (label: tr('Privacidade'), icon: PolyIconKind.shield),
      (label: tr('Dados e sistema'), icon: PolyIconKind.database),
    ];

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF, control: true):
            _openSettingsSearch,
        if (_searchOpen)
          const SingleActivator(LogicalKeyboardKey.escape):
              _closeSettingsSearch,
      },
      child: LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth.isFinite ? constraints.maxWidth : 1000.0;
        final hPad = (w * 0.032).clamp(20.0, 48.0);
        return SingleChildScrollView(
          controller: _scrollCtrl,
          padding: EdgeInsets.fromLTRB(hPad, 24, hPad, DesktopTokens.pageEndPadding),
          child: ValueListenableBuilder<String>(
            valueListenable: appLang,
            builder: (_, _, _) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(
                      child: FlowTextVeil(
                        padX: 24,
                        padY: 12,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _versionLabel.toUpperCase(),
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                letterSpacing: 1.4,
                                color: ink3,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              tr('Configurações'),
                              style: TextStyle(
                                fontSize: 28,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.6,
                                color: ink,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Tooltip(
                      message: tr('Buscar nas configurações (Ctrl+F)'),
                      child: Material(
                        color: _searchOpen
                            ? ink.withValues(alpha: isDark ? 0.14 : 0.10)
                            : ink.withValues(alpha: isDark ? 0.055 : 0.045),
                        shape: CircleBorder(
                          side: BorderSide(
                            color: ink.withValues(
                              alpha: _searchOpen ? 0.28 : 0.12,
                            ),
                            width: 1,
                          ),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: _searchOpen
                              ? _closeSettingsSearch
                              : _openSettingsSearch,
                          child: SizedBox.square(
                            dimension: 32,
                            child: Center(
                              child: PolyMinimalIcon(
                                PolyIconKind.search,
                                size: 15,
                                color: ink.withValues(
                                  alpha: _searchOpen ? 0.96 : 0.78,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                AnimatedSize(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.topCenter,
                  child: !_searchOpen
                      ? const SizedBox.shrink()
                      : Padding(
                          padding: const EdgeInsets.only(top: 16),
                          child: Container(
                            height: 40,
                            padding: const EdgeInsets.only(left: 13, right: 8),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? Colors.white.withValues(alpha: 0.042)
                                  : Colors.white,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: ink.withValues(alpha: 0.22),
                                width: 1,
                              ),
                            ),
                            child: Row(
                              children: [
                                PolyMinimalIcon(
                                  PolyIconKind.search,
                                  size: 15,
                                  color: ink2,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: TextField(
                                    controller: _searchCtrl,
                                    focusNode: _searchFocus,
                                    onChanged: (v) =>
                                        setState(() => _searchQuery = v),
                                    style: TextStyle(
                                      fontSize: 13.4,
                                      color: ink,
                                    ),
                                    decoration: InputDecoration(
                                      isDense: true,
                                      border: InputBorder.none,
                                      contentPadding: EdgeInsets.zero,
                                      hintText: tr('Buscar nas configurações…'),
                                      hintStyle: TextStyle(
                                        fontSize: 13.4,
                                        color: ink3,
                                      ),
                                    ),
                                  ),
                                ),
                                MouseRegion(
                                  cursor: SystemMouseCursors.click,
                                  child: GestureDetector(
                                    onTap: _closeSettingsSearch,
                                    child: Container(
                                      width: 24,
                                      height: 24,
                                      decoration: BoxDecoration(
                                        color: ink.withValues(alpha: 0.08),
                                        shape: BoxShape.circle,
                                      ),
                                      alignment: Alignment.center,
                                      child: Icon(
                                        Icons.close_rounded,
                                        size: 14,
                                        color: ink2,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                ),
                const SizedBox(height: 20),
                if (_searchQuery.trim().isNotEmpty)
                  _buildSearchResults(
                    isDark: isDark,
                    ink: ink,
                    ink2: ink2,
                    ink3: ink3,
                    hairline: hairline,
                  )
                else ...[
                // Architectural underline tab bar
                Container(
                  decoration: BoxDecoration(
                    border: Border(bottom: BorderSide(color: hairline, width: 1)),
                  ),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (var i = 0; i < tabs.length; i++) ...[
                          if (i > 0) const SizedBox(width: 26),
                          MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () {
                                if (_tab == i) {
                                  if (i == 0 &&
                                      _interfaceSubView !=
                                          _InterfaceSubView.root) {
                                    _setInterfaceSubView(
                                      _InterfaceSubView.root,
                                    );
                                  }
                                  return;
                                }
                                tick();
                                widget.nav.settingsTab = i;
                                setState(() {
                                  _tab = i;
                                  if (i != 0) {
                                    _interfaceSubView = _InterfaceSubView.root;
                                  }
                                });
                                _ensureTabLoaded(i);
                                if (i == 4 && _storageLoaded && !_inWidgetTest) {
                                  unawaited(_loadStorageState());
                                }
                              },
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 160),
                                padding: const EdgeInsets.only(bottom: 11),
                                decoration: BoxDecoration(
                                  border: Border(
                                    bottom: BorderSide(
                                      color: _tab == i
                                          ? ink
                                          : Colors.transparent,
                                      width: 2,
                                    ),
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    PolyMinimalIcon(
                                      tabs[i].icon,
                                      size: 16,
                                      color: _tab == i ? ink : ink2,
                                      active: _tab == i,
                                    ),
                                    const SizedBox(width: 7),
                                    Text(
                                      tabs[i].label,
                                      style: TextStyle(
                                        fontSize: 13.4,
                                        fontWeight: _tab == i
                                            ? FontWeight.w700
                                            : FontWeight.w500,
                                        color: _tab == i ? ink : ink2,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                DesktopHorizontalTabTransition(
                  tabIndex: _tab,
                  slidePx: 20.0,
                  child: KeyedSubtree(
                    key: ValueKey<int>(_tab),
                    child: switch (_tab) {
                      0 => _buildInterfaceTab(cs),
                      1 => _buildPlaybackTab(cs),
                      2 => _buildWaveTab(cs),
                      3 => _buildPrivacyTab(cs),
                      _ => _buildStorageTab(cs),
                    },
                  ),
                ),
                ],
              ],
            ),
          ),
        );
      },
    ),
    );
  }

  Widget _buildSubPageHeader(
    ColorScheme cs, {
    required String backLabel,
    required String title,
    String? subtitle,
    required VoidCallback onBack,
    Widget? trailing,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? Colors.white : const Color(0xFF101012);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Material(
              color: ink.withValues(alpha: isDark ? 0.055 : 0.045),
              shape: StadiumBorder(
                side: BorderSide(color: ink.withValues(alpha: 0.11), width: 1),
              ),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: onBack,
                hoverColor: ink.withValues(alpha: 0.08),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 6, 13, 6),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.arrow_back_rounded,
                        size: 15,
                        color: ink.withValues(alpha: 0.80),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        backLabel,
                        style: TextStyle(
                          fontSize: 12.2,
                          fontWeight: FontWeight.w500,
                          color: ink.withValues(alpha: 0.84),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (trailing != null) ...[
              const Spacer(),
              trailing,
            ],
          ],
        ),
        const SizedBox(height: 14),
        Text(
          title,
          style: TextStyle(
            fontSize: 23,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.45,
            color: ink,
          ),
        ),
        if (subtitle != null) ...[
          const SizedBox(height: 3),
          Text(
            subtitle,
            style: TextStyle(
              fontSize: 12.8,
              color: ink.withValues(alpha: 0.50),
            ),
          ),
        ],
      ],
    );
  }

  Future<void> _resetAllAppearance() async {
    await _resetPresetAccent();
    final g = appGradient.value;
    if (g.mode != 'off' || g.vivid) {
      await saveAppGradient(g.copyWith(mode: 'off', vivid: false));
    }
    tick();
    _snack(tr('Aparência redefinida'));
  }

  Widget _buildThemeLibraryLauncherCard(ColorScheme cs) {
    return ListenableBuilder(
      listenable: Listenable.merge([themePreset, themeAccent]),
      builder: (context, _) {
        final isDark = Theme.of(context).brightness == Brightness.dark;
        final ink = isDark ? const Color(0xFFF6F6F8) : const Color(0xFF111214);
        final ink2 = ink.withValues(alpha: isDark ? 0.56 : 0.58);
        final hairline = ink.withValues(alpha: isDark ? 0.09 : 0.11);
        final active =
            activeThemePreset() ?? presetById(defaultThemePresetId)!;
        return Container(
          key: const Key('desktop_theme_library_entry_card'),
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(color: hairline, width: 1),
              bottom: BorderSide(color: hairline, width: 1),
            ),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              hoverColor: ink.withValues(alpha: isDark ? 0.04 : 0.03),
              onTap: () => _setInterfaceSubView(_InterfaceSubView.themeLibrary),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 14),
                child: Row(
                  children: [
                    SizedBox(
                      width: 24,
                      child: Center(
                        child: PolyMinimalIcon(
                          PolyIconKind.palette,
                          size: 17.5,
                          color: ink2,
                        ),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            tr('Biblioteca de temas'),
                            style: TextStyle(
                              fontSize: 14.2,
                              fontWeight: FontWeight.w600,
                              color: ink,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${active.name} · ${tr(active.subtitle)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12.2, color: ink2),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    Container(
                      height: 30,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      decoration: BoxDecoration(
                        color: ink.withValues(alpha: isDark ? 0.055 : 0.045),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: ink.withValues(alpha: 0.12),
                          width: 1,
                        ),
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        '${polyThemePresets.length} ${tr('temas')} →',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: ink.withValues(alpha: 0.88),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildSwatchSquare({
    required Color color,
    required bool selected,
    required bool isDark,
    required VoidCallback onTap,
    String? tooltip,
  }) {
    final ink = isDark ? Colors.white : const Color(0xFF101012);
    final box = MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          width: 24,
          height: 24,
          padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(7),
            border: Border.all(
              color: selected ? ink : Colors.transparent,
              width: 1.6,
            ),
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(4.5),
              border: Border.all(
                color: ink.withValues(alpha: 0.16),
                width: 0.8,
              ),
            ),
          ),
        ),
      ),
    );
    return tooltip != null ? Tooltip(message: tooltip, child: box) : box;
  }

  Widget _buildSwatchToolBtn({
    required bool isDark,
    required String tooltip,
    required Widget child,
    required VoidCallback onTap,
  }) {
    final ink = isDark ? Colors.white : const Color(0xFF101012);
    return Tooltip(
      message: tooltip,
      child: Material(
        color: ink.withValues(alpha: isDark ? 0.055 : 0.045),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(7),
          side: BorderSide(color: ink.withValues(alpha: 0.12), width: 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox.square(
            dimension: 26,
            child: Center(child: child),
          ),
        ),
      ),
    );
  }

  Widget _buildAppearanceSubPage(ColorScheme cs) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? const Color(0xFFF6F6F8) : const Color(0xFF111214);
    final ink2 = ink.withValues(alpha: isDark ? 0.56 : 0.58);
    return ValueListenableBuilder<String>(
      valueListenable: themePreset,
      builder: (context, _, _) {
        final flowMode = isFlowSurfacePreset();
        return Column(
          key: const ValueKey('interface_sub_appearance'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildSubPageHeader(
              cs,
              backLabel: tr('Aparência'),
              title: tr('Cores e fundo'),
              subtitle: tr('Estilo do tema, cor de destaque e iluminação do fundo'),
              onBack: () => _setInterfaceSubView(_InterfaceSubView.root),
              trailing: flowMode
                  ? null
                  : Material(
                      color: ink.withValues(alpha: isDark ? 0.055 : 0.045),
                      shape: StadiumBorder(
                        side: BorderSide(
                          color: ink.withValues(alpha: 0.12),
                          width: 1,
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: _resetAllAppearance,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.restart_alt_rounded,
                                size: 14.5,
                                color: ink.withValues(alpha: 0.84),
                              ),
                              const SizedBox(width: 5),
                              Text(
                                tr('Redefinir'),
                                style: TextStyle(
                                  fontSize: 12.2,
                                  fontWeight: FontWeight.w500,
                                  color: ink.withValues(alpha: 0.88),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
            ),
            const SizedBox(height: 18),
            _buildThemeLibraryLauncherCard(cs),
            if (!flowMode) ...[
              const SizedBox(height: 22),
              _SettingsSection(
                title: tr('Correção de cor do tema'),
                children: [
                  ListenableBuilder(
                    listenable: Listenable.merge([themePreset, themeAccent]),
                    builder: (_, _) {
                      final currentAccent = themeAccent.value;
                      final active = activeThemePreset();
                      final override = activePresetAccentOverride();
                      final activeName = _accentNames[currentAccent] != null
                          ? tr(_accentNames[currentAccent]!)
                          : (override != null
                              ? currentAccent
                              : tr('Cor original'));
                      final subtitleText = active != null
                          ? '$activeName · ${tr('Muda a cor do tema mantendo o estilo')}'
                          : activeName;
                      return _SettingsRow(
                        icon: Icons.color_lens_rounded,
                        minimalIcon: PolyIconKind.palette,
                        iconColor: ink2,
                        title: tr('Cor de destaque'),
                        subtitle: subtitleText,
                        below: Padding(
                          padding: const EdgeInsets.only(top: 10),
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              for (final entry in accents.entries)
                                _buildSwatchSquare(
                                  color: entry.value,
                                  selected: currentAccent == entry.key,
                                  isDark: isDark,
                                  tooltip: tr(
                                    _accentNames[entry.key] ?? entry.key,
                                  ),
                                  onTap: () => _saveAccent(entry.key),
                                ),
                              Container(
                                width: 1,
                                height: 18,
                                margin:
                                    const EdgeInsets.symmetric(horizontal: 2),
                                color: ink.withValues(alpha: 0.14),
                              ),
                              _buildSwatchToolBtn(
                                isDark: isDark,
                                tooltip: tr('Conta-gotas'),
                                onTap: () async {
                                  try {
                                    final picked =
                                        await openScreenOrImagePipette(
                                      context,
                                      initial:
                                          resolveAccentColor(currentAccent),
                                    );
                                    if (picked != null && mounted) {
                                      await _saveAccent(colorToHex(picked));
                                    }
                                  } catch (_) {}
                                },
                                child: Icon(
                                  Icons.colorize_rounded,
                                  size: 14,
                                  color: ink.withValues(alpha: 0.80),
                                ),
                              ),
                              _buildSwatchToolBtn(
                                isDark: isDark,
                                tooltip: tr('Cor personalizada'),
                                onTap: _openCustomAccentDialog,
                                child: Text(
                                  '#',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                    color: ink.withValues(alpha: 0.82),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                  ValueListenableBuilder<AppGradient>(
                    valueListenable: appGradient,
                    builder: (_, grad, _) {
                      final activeBgColor = grad.color ?? gradientColors.first;
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _SettingsRow(
                            icon: Icons.gradient_rounded,
                            minimalIcon: PolyIconKind.palette,
                            iconColor: ink2,
                            title: tr('Fundo do app e do perfil'),
                            subtitle: appLang.value == 'en'
                                ? 'Uniform matte theme by default, or optional soft backdrop'
                                : 'Tema fosco padrão ou iluminação suave do fundo',
                            trailing: PolySettingsDropdown<String>(
                              value: grad.mode,
                              minMenuWidth: 150,
                              options: [
                                PolyDropdownOption(
                                  value: 'off',
                                  label: tr('Desl.'),
                                ),
                                PolyDropdownOption(
                                  value: 'color',
                                  label: tr('Cor'),
                                ),
                                PolyDropdownOption(
                                  value: 'pinned',
                                  label: tr('Vitrine'),
                                ),
                                PolyDropdownOption(
                                  value: 'track',
                                  label: appLang.value == 'en'
                                      ? 'From track'
                                      : 'Da faixa',
                                ),
                              ],
                              onChanged: _setGradientMode,
                            ),
                            below: grad.mode == 'pinned'
                                ? Padding(
                                    padding: const EdgeInsets.only(top: 12),
                                    child: _ShowcaseArtStrip(
                                      tracks: _coverCandidates,
                                      selectedArt: grad.art ?? _pinnedArtUrl,
                                      onSelect: (url) async {
                                        try {
                                          await saveAppGradient(
                                            grad.copyWith(
                                              mode: 'pinned',
                                              art: url,
                                            ),
                                          );
                                          tick();
                                        } catch (_) {}
                                      },
                                    ),
                                  )
                                : grad.mode == 'color'
                                    ? Padding(
                                        padding: const EdgeInsets.only(top: 10),
                                        child: Wrap(
                                          spacing: 8,
                                          runSpacing: 8,
                                          crossAxisAlignment:
                                              WrapCrossAlignment.center,
                                          children: [
                                            for (final c in gradientColors)
                                              _buildSwatchSquare(
                                                color: c,
                                                selected:
                                                    grad.color?.toARGB32() ==
                                                        c.toARGB32(),
                                                isDark: isDark,
                                                onTap: () async {
                                                  try {
                                                    await saveAppGradient(
                                                      grad.copyWith(
                                                        mode: 'color',
                                                        color: c,
                                                      ),
                                                    );
                                                    tick();
                                                  } catch (_) {}
                                                },
                                              ),
                                            Container(
                                              width: 1,
                                              height: 18,
                                              margin:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 2,
                                              ),
                                              color: ink.withValues(alpha: 0.14),
                                            ),
                                            _buildSwatchToolBtn(
                                              isDark: isDark,
                                              tooltip: tr('Conta-gotas'),
                                              onTap: () async {
                                                try {
                                                  final picked =
                                                      await openScreenOrImagePipette(
                                                    context,
                                                    initial: activeBgColor,
                                                  );
                                                  if (picked != null &&
                                                      mounted) {
                                                    await saveAppGradient(
                                                      grad.copyWith(
                                                        mode: 'color',
                                                        color: picked,
                                                      ),
                                                    );
                                                    tick();
                                                  }
                                                } catch (_) {}
                                              },
                                              child: Icon(
                                                Icons.colorize_rounded,
                                                size: 14,
                                                color:
                                                    ink.withValues(alpha: 0.80),
                                              ),
                                            ),
                                            _buildSwatchToolBtn(
                                              isDark: isDark,
                                              tooltip: tr('Cor personalizada'),
                                              onTap: _openCustomBgColorDialog,
                                              child: Text(
                                                '#',
                                                style: TextStyle(
                                                  fontSize: 12.5,
                                                  fontWeight: FontWeight.w700,
                                                  color: ink.withValues(
                                                    alpha: 0.82,
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      )
                                    : null,
                          ),
                          _SettingsRow(
                            icon: Icons.auto_awesome_rounded,
                            minimalIcon: PolyIconKind.flame,
                            iconColor: ink2,
                            title: appLang.value == 'en'
                                ? 'Vivid gradient'
                                : 'Gradiente vivo',
                            subtitle: appLang.value == 'en'
                                ? 'Richer glow and clearer frosted glass panels'
                                : 'Brilho intenso no fundo e vidro dos painéis mais transparente',
                            trailing: PolySettingsSwitch(
                              value: grad.vivid && grad.mode != 'off',
                              onChanged: (next) async {
                                try {
                                  if (next && grad.mode == 'off') {
                                    await saveAppGradient(
                                      grad.copyWith(
                                        mode: 'color',
                                        color: grad.color ?? cs.primary,
                                        vivid: true,
                                      ),
                                    );
                                  } else {
                                    await saveAppGradient(
                                      grad.copyWith(vivid: next),
                                    );
                                  }
                                  tick();
                                } catch (_) {}
                              },
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _buildThemeLibrarySubPage(ColorScheme cs) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? Colors.white : const Color(0xFF101012);
    return ValueListenableBuilder<String>(
      valueListenable: themePreset,
      builder: (context, _, _) {
        final isLegacy = !isFlowSurfacePreset();
        return Column(
          key: const ValueKey('interface_sub_library'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildSubPageHeader(
              cs,
              backLabel: tr('Configurações'),
              title: tr('Biblioteca de temas'),
              subtitle: isLegacy
                  ? tr('Estilo clássico selecionado — cor e fundo podem ser ajustados separadamente')
                  : tr('Escolha o estilo da interface'),
              onBack: () => _setInterfaceSubView(_InterfaceSubView.root),
              trailing: isLegacy
                  ? Material(
                      color: ink.withValues(alpha: isDark ? 0.055 : 0.045),
                      shape: StadiumBorder(
                        side: BorderSide(
                          color: ink.withValues(alpha: 0.14),
                          width: 1,
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () =>
                            _setInterfaceSubView(_InterfaceSubView.appearance),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 13,
                            vertical: 6,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              PolyMinimalIcon(
                                PolyIconKind.palette,
                                size: 14,
                                color: ink.withValues(alpha: 0.86),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                '${tr('Cores e fundo')} →',
                                style: TextStyle(
                                  fontSize: 12.2,
                                  fontWeight: FontWeight.w600,
                                  color: ink.withValues(alpha: 0.90),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    )
                  : null,
            ),
            const SizedBox(height: 18),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: DesktopTokens.panelDecoration(context),
              child: ThemePresetPicker(
                desktop: true,
                persist: !_inWidgetTest,
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildTwoColSplit(Widget left, Widget right) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isDark = Theme.of(context).brightness == Brightness.dark;
        final ink = isDark ? const Color(0xFFF6F6F8) : const Color(0xFF111214);
        final hairline = ink.withValues(alpha: isDark ? 0.09 : 0.11);
        if (constraints.maxWidth < 740) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              left,
              const SizedBox(height: 24),
              right,
            ],
          );
        }
        final halfGap = constraints.maxWidth >= 1360 ? 38.0 : 28.0;
        return CustomPaint(
          painter: _SettingsCenterRulePainter(color: hairline),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Padding(
                  padding: EdgeInsets.only(right: halfGap),
                  child: left,
                ),
              ),
              Expanded(
                child: Padding(
                  padding: EdgeInsets.only(left: halfGap),
                  child: right,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildInterfaceTab(ColorScheme cs) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? const Color(0xFFF6F6F8) : const Color(0xFF111214);
    final ink2 = ink.withValues(alpha: isDark ? 0.56 : 0.58);
    final ink3 = ink.withValues(alpha: isDark ? 0.34 : 0.40);

    final leftCol = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text(
              tr('TEMA E VISUAL'),
              style: TextStyle(
                fontSize: 10.2,
                fontWeight: FontWeight.w600,
                letterSpacing: 1.35,
                color: ink3,
              ),
            ),
            const Spacer(),
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _setInterfaceSubView(_InterfaceSubView.themeLibrary),
                child: Text(
                  '${tr('TODOS OS TEMAS')} ›',
                  style: TextStyle(
                    fontSize: 10.2,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 1.2,
                    color: ink2,
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        PolyQuickThemeRow(
          onSelectDark: () => _applyQuickPreset(flowDarkPresetId),
          onSelectLight: () => _applyQuickPreset(flowLightPresetId),
        ),
        const SizedBox(height: 10),
        _SettingsSection(
          title: '',
          children: [
            ValueListenableBuilder<ProgressBarCompanion>(
              valueListenable: progressBarCompanion,
              builder: (context, companion, _) {
                final sub = switch (companion) {
                  ProgressBarCompanion.none => tr(
                      'Barra espectral com cápsula e brilho',
                    ),
                  ProgressBarCompanion.waveform => tr(
                      'Barras acústicas verticais',
                    ),
                  ProgressBarCompanion.car => tr(
                      'Carrinho com rastro vermelho e faróis',
                    ),
                  ProgressBarCompanion.duck => tr(
                      'O patinho pulsa no ritmo do grave',
                    ),
                  ProgressBarCompanion.nyan => tr(
                      'Gato Nyan com arco-íris de 6 faixas',
                    ),
                  ProgressBarCompanion.cosmic => tr(
                      'Gradiente cósmico e poeira estelar',
                    ),
                };
                return _SettingsRow(
                  icon: Icons.linear_scale_rounded,
                  minimalIcon: PolyIconKind.pbLine,
                  iconColor: ink2,
                  title: tr('Estilo da barra de progresso'),
                  subtitle: sub,
                  trailing: PolySettingsDropdown<ProgressBarCompanion>(
                    value: companion,
                    options: [
                      PolyDropdownOption(
                        value: ProgressBarCompanion.none,
                        label: tr('Barra'),
                        iconKind: PolyIconKind.pbLine,
                      ),
                      PolyDropdownOption(
                        value: ProgressBarCompanion.waveform,
                        label: tr('Onda'),
                        iconKind: PolyIconKind.pbWave,
                      ),
                      PolyDropdownOption(
                        value: ProgressBarCompanion.car,
                        label: tr('Carrinho'),
                        iconKind: PolyIconKind.pbCar,
                      ),
                      PolyDropdownOption(
                        value: ProgressBarCompanion.duck,
                        label: tr('Patinho'),
                        iconKind: PolyIconKind.pbDuck,
                      ),
                      PolyDropdownOption(
                        value: ProgressBarCompanion.nyan,
                        label: 'Nyan',
                        iconKind: PolyIconKind.pbNyan,
                      ),
                      PolyDropdownOption(
                        value: ProgressBarCompanion.cosmic,
                        label: tr('Espaço'),
                        iconKind: PolyIconKind.pbCosmic,
                      ),
                    ],
                    onChanged: (v) {
                      tick();
                      unawaited(setProgressBarCompanion(v));
                    },
                  ),
                  below: PolyProgressBarPreviewStrip(style: companion),
                );
              },
            ),
            ValueListenableBuilder<double>(
              valueListenable: desktopUiZoom,
              builder: (_, zoom, _) => _SettingsRow(
                icon: Icons.zoom_in_rounded,
                minimalIcon: PolyIconKind.zoom,
                iconColor: ink2,
                title: tr('Escala da interface'),
                subtitle: tr('Tamanho da fonte e dos elementos'),
                trailing: PolySettingsDropdown<double>(
                  value: _snapZoom(zoom),
                  minMenuWidth: 140,
                  options: const [
                    PolyDropdownOption(value: 0.9, label: '90%'),
                    PolyDropdownOption(value: 1.0, label: '100%'),
                    PolyDropdownOption(value: 1.1, label: '110%'),
                    PolyDropdownOption(value: 1.25, label: '125%'),
                  ],
                  onChanged: (z) async {
                    await setDesktopUiZoom(z);
                    tick();
                  },
                ),
              ),
            ),
            AnimatedBuilder(
              animation: widget.nav,
              builder: (_, _) {
                final enabled = widget.nav.rightSideEnabled;
                return _SettingsRow(
                  icon: Icons.view_sidebar_rounded,
                  minimalIcon: PolyIconKind.sidebarToggle,
                  iconColor: ink2,
                  title: tr('Painel lateral da fila'),
                  subtitle: tr('Fila, letra e semelhantes à direita'),
                  trailing: PolySettingsSwitch(
                    value: enabled,
                    onChanged: widget.nav.setRightSideEnabled,
                  ),
                );
              },
            ),
            ValueListenableBuilder<bool>(
              valueListenable: snowEnabled,
              builder: (_, on, _) => _SettingsRow(
                key: const Key('ny_snow_settings_card'),
                icon: Icons.ac_unit_rounded,
                minimalIcon: PolyIconKind.snow,
                iconColor: ink2,
                title: tr('Neve de Ano-Novo'),
                subtitle: tr('Neve suave sobre a interface'),
                trailing: PolySettingsSwitch(
                  key: const Key('ny_snow_switch'),
                  value: on,
                  onChanged: (v) {
                    tick();
                    unawaited(setSnowEnabled(v));
                  },
                ),
              ),
            ),
          ],
        ),
      ],
    );

    final rightCol = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SettingsSection(
          title: tr('Comportamento e sistema'),
          children: [
            ValueListenableBuilder<AnimationQuality>(
              valueListenable: animQuality,
              builder: (context, q, _) => _SettingsRow(
                icon: Icons.motion_photos_on_rounded,
                minimalIcon: PolyIconKind.clock,
                iconColor: ink2,
                title: tr('Animações da interface'),
                subtitle: tr('Fluidez das transições e da onda de fundo'),
                trailing: PolySettingsDropdown<AnimationQuality>(
                  value: q,
                  minMenuWidth: 165,
                  options: [
                    PolyDropdownOption(
                      value: AnimationQuality.smooth,
                      label: tr('Todos'),
                    ),
                    PolyDropdownOption(
                      value: AnimationQuality.reduced,
                      label: tr('Mínimo'),
                    ),
                    PolyDropdownOption(
                      value: AnimationQuality.off,
                      label: tr('Desl.'),
                    ),
                  ],
                  onChanged: (v) {
                    tick();
                    unawaited(setAnimQuality(v));
                  },
                ),
              ),
            ),
            ValueListenableBuilder<AnimPausePolicy>(
              valueListenable: animPausePolicy,
              builder: (context, policy, _) => _SettingsRow(
                icon: Icons.energy_savings_leaf_rounded,
                minimalIcon: PolyIconKind.windowPause,
                iconColor: ink2,
                title: tr('Pausar animações'),
                subtitle: tr('Economia de GPU com a janela inativa'),
                trailing: PolySettingsDropdown<AnimPausePolicy>(
                  value: policy,
                  minMenuWidth: 175,
                  options: [
                    PolyDropdownOption(
                      value: AnimPausePolicy.unfocused,
                      label: tr('Em 2º plano'),
                    ),
                    PolyDropdownOption(
                      value: AnimPausePolicy.minimized,
                      label: tr('Minimizado'),
                    ),
                    PolyDropdownOption(
                      value: AnimPausePolicy.never,
                      label: tr('Sempre'),
                    ),
                  ],
                  onChanged: (v) {
                    tick();
                    unawaited(setAnimPausePolicy(v));
                  },
                ),
              ),
            ),
            _SettingsRow(
              icon: Icons.translate_rounded,
              minimalIcon: PolyIconKind.globe,
              iconColor: ink2,
              title: tr('Idioma / Language'),
              subtitle: appLang.value == 'en'
                  ? 'Interface language'
                  : 'Idioma da interface do aplicativo',
              trailing: PolySettingsDropdown<String>(
                value: appLang.value,
                minMenuWidth: 155,
                options: const [
                  PolyDropdownOption(value: 'pt', label: 'Português'),
                  PolyDropdownOption(value: 'en', label: 'English'),
                ],
                onChanged: (code) async {
                  await setLang(code);
                  if (mounted) setState(() {});
                },
              ),
            ),
            _SettingsRow(
              icon: Icons.keyboard_rounded,
              minimalIcon: PolyIconKind.keyboard,
              iconColor: ink2,
              title: tr('Atalhos de teclado'),
              subtitle: tr('Combinações globais e locais'),
              onTap: _openKeybindsDialog,
              trailing: PolySettingsButton(
                label: tr('Abrir'),
                onPressed: _openKeybindsDialog,
              ),
            ),
            ValueListenableBuilder<String>(
              valueListenable: themePreset,
              builder: (_, _, _) {
                if (isFlowSurfacePreset()) return const SizedBox.shrink();
                return _SettingsRow(
                  key: const Key('desktop_appearance_entry_card'),
                  icon: Icons.palette_outlined,
                  minimalIcon: PolyIconKind.palette,
                  iconColor: ink2,
                  title: tr('Cores e fundo'),
                  subtitle: tr('Destaque, gradiente da capa ou cor personalizada'),
                  onTap: () =>
                      _setInterfaceSubView(_InterfaceSubView.appearance),
                  trailing: PolySettingsButton(
                    label: tr('Configurar'),
                    onPressed: () =>
                        _setInterfaceSubView(_InterfaceSubView.appearance),
                  ),
                );
              },
            ),
          ],
        ),
      ],
    );

    final Widget content = switch (_interfaceSubView) {
      _InterfaceSubView.appearance => _buildAppearanceSubPage(cs),
      _InterfaceSubView.themeLibrary => _buildThemeLibrarySubPage(cs),
      _InterfaceSubView.root => Column(
          key: const ValueKey('interface_sub_root'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildTwoColSplit(leftCol, rightCol),
            const SizedBox(height: 24),
            _SettingsSection(
              title: tr('Perfil'),
              children: const [
                ProfileThemeSourcePanel(desktop: true),
              ],
            ),
          ],
        ),
    };
    return AnimatedSwitcher(
      duration: isAnimationsOff
          ? Duration.zero
          : const Duration(milliseconds: 200),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: (child, anim) => FadeTransition(
        opacity: anim,
        child: child,
      ),
      child: content,
    );
  }

  double _snapZoom(double z) {
    const allowed = [0.9, 1.0, 1.1, 1.25];
    var best = 1.0;
    var bestDiff = 999.0;
    for (final a in allowed) {
      final d = (a - z).abs();
      if (d < bestDiff) {
        best = a;
        bestDiff = d;
      }
    }
    return best;
  }

  Widget _buildWaveTab(ColorScheme cs) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final canvasBg = isDark ? const Color(0xFF000000) : const Color(0xFFF4F3EE);
    final ink = isDark ? const Color(0xFFFFFFFF) : const Color(0xFF141416);
    final ink2 = ink.withValues(alpha: isDark ? 0.56 : 0.58);

    return ListenableBuilder(
      listenable: Listenable.merge([
        waveMood,
        waveCharacter,
        waveDurationFilter,
        waveShowStreak,
        waveWarm,
        waveListenedCount,
        waveStreak,
        waveBans,
      ]),
      builder: (_, _) {
        final warm = waveWarm.value || waveListenedCount.value >= 30;
        final leftCol = _SettingsSection(
          title: tr('Fluxo personalizado'),
          children: [
            _SettingsRow(
              icon: Icons.waves_rounded,
              minimalIcon: PolyIconKind.wave,
              iconColor: ink2,
              title: tr('Minha Onda'),
              subtitle: warm
                  ? tr('A seleção segue o seu gosto e o histórico de reprodução')
                  : '${waveListenedCount.value} / 30 ${tr('reproduções até liberar os estilos')}',
              trailing: Wrap(
                spacing: 8,
                runSpacing: 6,
                alignment: WrapAlignment.end,
                children: [
                  PolySettingsButton(
                    label: tr('Ligar'),
                    primary: true,
                    onPressed: () async {
                      final a = _safeAudio();
                      if (a == null) {
                        _snack(tr('O player não foi inicializado'));
                        return;
                      }
                      try {
                        final list = await smartWave();
                        if (list.isNotEmpty) {
                          await a.playList(
                            list,
                            0,
                            more: smartWave,
                            wave: true,
                          );
                        }
                      } catch (e) {
                        _snack('${tr('Erro')}: $e');
                      }
                    },
                  ),
                  PolySettingsButton(
                    label: tr('Redefinir'),
                    onPressed: () async {
                      try {
                        await setWaveMood(0);
                        await setWaveCharacter(0);
                        await setWaveDurationFilter(true);
                        _rebuildWaveIfPlaying();
                        tick();
                      } catch (e) {
                        _snack('${tr('Erro')}: $e');
                      }
                    },
                  ),
                ],
              ),
            ),
            _SettingsRow(
              icon: Icons.mood_rounded,
              minimalIcon: PolyIconKind.wave,
              iconColor: ink2,
              title: tr('Humor da onda'),
              subtitle: tr('Vetor emocional do fluxo'),
              trailing: PolySettingsDropdown<int>(
                value: waveMood.value,
                minMenuWidth: 180,
                options: [
                  PolyDropdownOption(value: 0, label: tr('Qualquer')),
                  PolyDropdownOption(value: 2, label: tr('Animado')),
                  PolyDropdownOption(value: 3, label: tr('Calmo')),
                  PolyDropdownOption(value: 1, label: tr('Triste')),
                  PolyDropdownOption(value: 4, label: tr('Sombrio')),
                ],
                onChanged: (id) async {
                  tick();
                  try {
                    await setWaveMood(id);
                    _rebuildWaveIfPlaying();
                  } catch (e) {
                    _snack('${tr('Erro')}: $e');
                  }
                },
              ),
            ),
            _SettingsRow(
              icon: Icons.explore_rounded,
              minimalIcon: PolyIconKind.tune,
              iconColor: ink2,
              title: tr('Estilo do fluxo'),
              subtitle: warm
                  ? tr('Com que frequência sugerir faixas desconhecidas')
                  : tr('Libera após 30 faixas ouvidas na onda'),
              trailing: PolySettingsDropdown<int>(
                value: waveCharacter.value,
                minMenuWidth: 185,
                options: [
                  PolyDropdownOption(value: 0, label: tr('Tudo')),
                  PolyDropdownOption(
                    value: 1,
                    label: tr('Curtidas'),
                    locked: !warm,
                  ),
                  PolyDropdownOption(
                    value: 2,
                    label: tr('Desconhecido'),
                    locked: !warm,
                  ),
                  PolyDropdownOption(
                    value: 3,
                    label: tr('Popular'),
                    locked: !warm,
                  ),
                ],
                onChanged: (id) async {
                  if (!warm && id != 0) {
                    _snack(
                      tr(
                        'Ouça mais algumas faixas para liberar todos os modos',
                      ),
                    );
                    return;
                  }
                  tick();
                  try {
                    await setWaveCharacter(id);
                    _rebuildWaveIfPlaying();
                  } catch (e) {
                    _snack('${tr('Erro')}: $e');
                  }
                },
              ),
            ),
          ],
        );

        final rightCol = _SettingsSection(
          title: tr('Filtros e sequência'),
          children: [
            _SettingsRow(
              icon: Icons.schedule_rounded,
              minimalIcon: PolyIconKind.clock,
              iconColor: ink2,
              title: tr('Filtro de duração'),
              subtitle: tr(
                'Excluir faixas curtas demais e muito longas',
              ),
              trailing: PolySettingsSwitch(
                value: waveDurationFilter.value,
                onChanged: (v) async {
                  try {
                    await setWaveDurationFilter(v);
                    _rebuildWaveIfPlaying();
                  } catch (e) {
                    _snack('${tr('Erro')}: $e');
                  }
                },
              ),
            ),
            _SettingsRow(
              icon: Icons.local_fire_department_rounded,
              minimalIcon: PolyIconKind.flame,
              iconColor: ink2,
              title: tr('Chama de faixas seguidas'),
              subtitle: waveStreak.value.streak > 0
                  ? '${tr('Sequência atual')}: ${waveStreak.value.streak}'
                  : tr('Mostrar a sequência de faixas ouvidas sem pular'),
              trailing: PolySettingsSwitch(
                value: waveShowStreak.value,
                onChanged: (v) async {
                  try {
                    await setWaveShowStreak(v);
                  } catch (e) {
                    _snack('${tr('Erro')}: $e');
                  }
                },
              ),
            ),
            _SettingsRow(
              icon: Icons.favorite_outline_rounded,
              minimalIcon: PolyIconKind.heart,
              iconColor: ink2,
              title: tr('Artistas favoritos'),
              subtitle: tr('Escolha artistas — a onda se adapta a eles'),
              onTap: _openWaveTastePicker,
              trailing: Wrap(
                spacing: 10,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                alignment: WrapAlignment.end,
                children: [
                  if (_waveFollowedArtists.isNotEmpty)
                    WaveFollowedArtistsPreview(
                      artists: [
                        for (final a in _waveFollowedArtists)
                          (name: a.name, avatar: a.avatar),
                      ],
                      cutoutColor: canvasBg,
                      avatarSize: 24,
                    ),
                  PolySettingsButton(
                    label: tr('Escolher'),
                    onPressed: _openWaveTastePicker,
                  ),
                ],
              ),
            ),
            _SettingsRow(
              icon: Icons.shuffle_rounded,
              minimalIcon: PolyIconKind.shuffle,
              iconColor: ink2,
              title: tr('Agitar a onda'),
              subtitle: tr('Mudar a direção atual e descobrir novos artistas'),
              onTap: _shakingWave ? null : _onShakeWave,
              trailing: PolySettingsButton(
                label: tr('Agitar'),
                leading: _shakingWave
                    ? SizedBox.square(
                        dimension: 13,
                        child: PolyLiquidLoader(
                          strokeWidth: 1.8,
                          color: ink,
                        ),
                      )
                    : null,
                onPressed: _shakingWave ? null : _onShakeWave,
              ),
            ),
            _SettingsRow(
              icon: Icons.block_rounded,
              minimalIcon: PolyIconKind.ban,
              iconColor: ink2,
              title: tr('Artistas ocultos'),
              subtitle: waveBans.value.isEmpty
                  ? tr('Ninguém oculto')
                  : '${waveBans.value.length} ${tr('ocultos da onda')}',
              trailing: PolySettingsButton(
                label: waveBans.value.isEmpty
                    ? tr('Abrir')
                    : '${tr('Abrir')} (${waveBans.value.length})',
                onPressed: _openWaveBansDialog,
              ),
            ),
          ],
        );

        return _buildTwoColSplit(leftCol, rightCol);
      },
    );
  }

  Widget _buildPlaybackTab(ColorScheme cs) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? const Color(0xFFF6F6F8) : const Color(0xFF111214);
    final ink2 = ink.withValues(alpha: isDark ? 0.56 : 0.58);
    final a = _safeAudio();

    String sleepSubtitle() {
      if (a == null) return tr('Desligado');
      final at = a.sleepAt;
      final trk = a.sleepAfterTracks;
      if (trk != null && trk > 0) {
        return '${tr('Após faixas')}: $trk';
      }
      if (at != null && at.isAfter(DateTime.now())) {
        final mins = at.difference(DateTime.now()).inMinutes + 1;
        return '${tr('Em')} $mins ${tr('min')}';
      }
      return tr('Desligado');
    }

    final leftCol = _SettingsSection(
      title: tr('Reprodução e saída'),
      children: [
        _SettingsRow(
            icon: Icons.speaker_rounded,
            minimalIcon: PolyIconKind.speaker,
            iconColor: ink2,
            title: _outputDeviceLabel,
            subtitle: _selectedWasapiDevice ?? tr('Padrão do sistema'),
            trailing: PolySettingsButton(
              label: tr('Escolher'),
              onPressed: _openWasapiDialog,
            ),
          ),
        _SettingsRow(
          icon: Icons.tune_rounded,
          minimalIcon: PolyIconKind.eq,
          iconColor: ink2,
          title: tr('Equalizador'),
          subtitle: tr('Predefinição geral e individual para cada faixa'),
          trailing: PolySettingsButton(
            label: tr('Abrir'),
            primary: true,
            onPressed: () => showDesktopEqualizerDialog(context),
          ),
        ),
        _SettingsRow(
          icon: Icons.high_quality_rounded,
          minimalIcon: PolyIconKind.quality,
          iconColor: ink2,
          title: tr('Qualidade do streaming'),
          subtitle: tr('Escolhe automaticamente o melhor bitrate'),
          trailing: PolySettingsDropdown<String>(
            value: const ['0', '160', '64'].contains(_streamKbps)
                ? _streamKbps
                : '0',
            minMenuWidth: 205,
            options: [
              PolyDropdownOption(
                value: '0',
                label: tr('Alta'),
                subtitle: tr('Qualidade máx.'),
              ),
              PolyDropdownOption(
                value: '160',
                label: tr('Normal'),
                subtitle: '128–160 kbps',
              ),
              PolyDropdownOption(
                value: '64',
                label: tr('Economia'),
                subtitle: tr('Tráfego mín.'),
              ),
            ],
            onChanged: (v) async {
              final normalized = normalizeDesktopStreamKbps(v);
              setState(() => _streamKbps = normalized);
              try {
                await setSetting(key: 'stream_kbps', value: normalized);
                await setStreamQuality(maxKbps: int.tryParse(normalized) ?? 0);
              } catch (_) {}
              tick();
            },
          ),
        ),
        _SettingsRow(
          icon: Icons.blur_on_rounded,
          minimalIcon: PolyIconKind.crossfade,
          iconColor: ink2,
          title: tr('Transições suaves'),
          subtitle: tr('Crossfade ao trocar de faixa'),
          trailing: PolySettingsDropdown<int>(
            value: _fadeSec,
            minMenuWidth: 145,
            options: [
              PolyDropdownOption(value: 0, label: tr('Desl.')),
              PolyDropdownOption(value: 3, label: '3 ${tr('s')}'),
              PolyDropdownOption(value: 6, label: '6 ${tr('s')}'),
            ],
            onChanged: (v) async {
              setState(() => _fadeSec = v);
              _safeAudio()?.fadeSec = v;
              try {
                await setSetting(key: 'audio_fade', value: '$v');
              } catch (_) {}
              tick();
            },
          ),
        ),
        _SettingsRow(
          icon: Icons.graphic_eq_rounded,
          minimalIcon: PolyIconKind.normalize,
          iconColor: ink2,
          title: tr('Nivelar o volume'),
          subtitle: tr('Mesmo nível de volume entre as faixas'),
          trailing: PolySettingsSwitch(
            value: _normLoudness,
            onChanged: (v) async {
              setState(() => _normLoudness = v);
              try {
                await setSetting(
                  key: 'audio_norm_loudness',
                  value: v ? '1' : '0',
                );
                await _safeAudio()?.setLoudnessNorm(v);
              } catch (_) {}
            },
          ),
        ),
      ],
    );

    final rightCol = _SettingsSection(
      title: tr('Timer e cache'),
      children: [
        _SettingsRow(
          icon: Icons.bedtime_rounded,
          minimalIcon: PolyIconKind.moon,
          iconColor: ink2,
          title: tr('Timer de sono'),
          subtitle: sleepSubtitle(),
          trailing: PolySettingsButton(
            label: tr('Configurar'),
            onPressed: () async {
              await showDesktopSleepDialog(context);
              if (mounted) setState(() {});
            },
          ),
        ),
        ValueListenableBuilder<bool>(
          valueListenable: cacheOn,
          builder: (_, enabled, _) => _SettingsRow(
            icon: Icons.cached_rounded,
            minimalIcon: PolyIconKind.cache,
            iconColor: ink2,
            title: tr('Guardar faixas em cache'),
            subtitle: _loadingStorage
                ? tr('Calculando...')
                : _formatCacheStat(_cacheCount, _cacheMb),
            trailing: PolySettingsSwitch(
              value: enabled,
              onChanged: (v) async {
                cacheOn.value = v;
                try {
                  await setSetting(
                    key: 'cache_enabled',
                    value: v ? '1' : '0',
                  );
                  await setCacheEnabled(on_: v);
                } catch (_) {}
              },
            ),
          ),
        ),
        _SettingsRow(
          icon: Icons.data_usage_rounded,
          minimalIcon: PolyIconKind.database,
          iconColor: ink2,
          title: tr('Limite do cache'),
          subtitle: tr('Máximo de arquivos temporários'),
          trailing: PolySettingsDropdown<int>(
            value: _cacheLimitMb,
            minMenuWidth: 150,
            options: const [
              PolyDropdownOption(value: 256, label: '256 MB'),
              PolyDropdownOption(value: 512, label: '512 MB'),
              PolyDropdownOption(value: 1024, label: '1 GB'),
              PolyDropdownOption(value: 2048, label: '2 GB'),
            ],
            onChanged: (mb) async {
              setState(() => _cacheLimitMb = mb);
              try {
                await setSetting(key: 'cache_limit_mb', value: '$mb');
                await setCacheLimitMb(mb: BigInt.from(mb));
              } catch (_) {}
            },
          ),
        ),
      ],
    );

    return _buildTwoColSplit(
      leftCol,
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          rightCol,
          const SizedBox(height: 24),
          _SettingsSection(
            title: tr('Letras'),
            children: [
              _SettingsRow(
                icon: Icons.lyrics_rounded,
                minimalIcon: PolyIconKind.lyrics,
                iconColor: ink2,
                title: tr('Fontes das letras'),
                subtitle: tr('De onde vêm as letras e em que ordem'),
                trailing: PolySettingsButton(
                  label: tr('Configurar'),
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => const LyricSourcesDialog(),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 24),
          ListenableBuilder(
            listenable: Listenable.merge([SoloistService.instance, spotifyUser, spotifySigningIn]),
            builder: (_, _) => _buildSoloistSection(ink2),
          ),
        ],
      ),
    );
  }

  String _soloistStatus(SoloistService s) => switch (s.state) {
        SoloistState.off => '',
        SoloistState.noProgram => tr('Escolha o programa para continuar'),
        SoloistState.noKey => tr('Adicione a chave de API para continuar'),
        SoloistState.starting => tr('Iniciando...'),
        SoloistState.pairing => tr(
            'Abra o Spotify na mesma rede, toque em Dispositivos e escolha Waveform',
          ),
        SoloistState.ready when s.detail != null =>
          '${tr('A última faixa do Spotify tocou por outra fonte')}'
              '${s.detail!.isEmpty ? '' : ': ${s.detail}'}',
        SoloistState.ready => tr('Conectado ao Spotify'),
        SoloistState.expired =>
          tr('Esta versão do Soloist expirou. Baixe a nova e escolha de novo'),
        SoloistState.error => '${tr('O Soloist parou')}: ${s.detail ?? ''}',
      };

  Future<void> _spotifyAccount() async {
    if (spotifyUser.value != null) return signOutOfSpotify();
    if (!await signInToSpotify() && mounted) {
      _snack(tr('Não foi possível entrar no Spotify. Tente de novo'));
    }
  }

  Future<void> _pickSoloist() async {
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['exe'],
      );
      final path = files.isEmpty ? null : files.first.path;
      if (path == null) return;
      if (!await SoloistService.instance.setExe(path)) {
        _snack(tr('Este arquivo não é o soloist.exe'));
      }
    } catch (e) {
      _snack('${tr('Erro')}: $e');
    }
  }

  Widget _buildSoloistSection(Color ink2) {
    final s = SoloistService.instance;
    return _SettingsSection(
      title: 'Spotify Soloist',
      children: [
        _SettingsRow(
          icon: Icons.podcasts_rounded,
          minimalIcon: PolyIconKind.speaker,
          iconColor: ink2,
          title: tr('Usar o Spotify Soloist'),
          subtitle: tr(
            'Usa só o Spotify no app inteiro e toca pela sua conta Premium, sem equalizador nem crossfade',
          ),
          trailing: PolySettingsSwitch(
            value: s.enabled,
            onChanged: (v) async {
              try {
                await s.setEnabled(v);
              } catch (e) {
                _snack('${tr('Erro')}: $e');
              }
            },
          ),
        ),
        if (s.enabled) ...[
          _SettingsRow(
            icon: Icons.person_rounded,
            minimalIcon: PolyIconKind.profile,
            iconColor: ink2,
            title: tr('Conta do Spotify'),
            subtitle: spotifySigningIn.value
                ? tr('Conclua o login no navegador')
                : spotifyUser.value == null
                    ? tr('Entre para que busca, artistas, álbuns e playlists venham do Spotify')
                    : '${tr('Conectado como')} ${spotifyUser.value}',
            trailing: spotifySigningIn.value
                ? PolySettingsButton(
                    label: tr('Abrir de novo'),
                    onPressed: _spotifyAccount,
                  )
                : PolySettingsButton(
                    label: spotifyUser.value == null ? tr('Entrar') : tr('Sair'),
                    primary: spotifyUser.value == null,
                    onPressed: _spotifyAccount,
                  ),
          ),
          _SettingsRow(
            icon: Icons.download_rounded,
            minimalIcon: PolyIconKind.download,
            iconColor: ink2,
            title: tr('Programa'),
            subtitle: s.exePath ?? tr('Baixe no site do Spotify e escolha o soloist.exe'),
            trailing: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                PolySettingsButton(
                  label: tr('Baixar'),
                  onPressed: () => launchUrl(
                    Uri.parse(
                      'https://developer.spotify.com/documentation/soloist/reference/downloads-and-updates',
                    ),
                    mode: LaunchMode.externalApplication,
                  ),
                ),
                PolySettingsButton(
                  label: tr('Escolher'),
                  primary: s.state == SoloistState.noProgram,
                  onPressed: _pickSoloist,
                ),
              ],
            ),
          ),
          if (s.state != SoloistState.noProgram) ...[
            _SettingsRow(
              icon: Icons.key_rounded,
              minimalIcon: PolyIconKind.shield,
              iconColor: ink2,
              title: tr('Chave de API'),
              subtitle: tr('Criada no site do Spotify com uma conta Premium'),
              trailing: PolySettingsButton(
                label: s.state == SoloistState.noKey ? tr('Adicionar') : tr('Trocar'),
                primary: s.state == SoloistState.noKey,
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => const _SoloistKeyDialog(),
                ),
              ),
            ),
            _SettingsRow(
              icon: Icons.link_rounded,
              minimalIcon: PolyIconKind.globe,
              iconColor: ink2,
              title: tr('Conexão'),
              subtitle: _soloistStatus(s),
              trailing: s.state == SoloistState.error
                  ? PolySettingsButton(
                      label: tr('Tentar de novo'),
                      primary: true,
                      onPressed: s.start,
                    )
                  : null,
            ),
          ],
        ],
      ],
    );
  }

  Widget _buildPrivacyTab(ColorScheme cs) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? const Color(0xFFF6F6F8) : const Color(0xFF111214);
    final ink2 = ink.withValues(alpha: isDark ? 0.56 : 0.58);

    final leftCol = _SettingsSection(
      title: tr('Privacidade e perfil'),
      children: [
        ValueListenableBuilder<bool>(
          valueListenable: incognitoOn,
          builder: (_, inc, _) => _SettingsRow(
            icon: Icons.visibility_off_rounded,
            minimalIcon: PolyIconKind.eyeOff,
            iconColor: ink2,
            title: tr('Modo anônimo'),
            subtitle: tr(
              'Não salvar o histórico de reprodução nem atualizar o gosto',
            ),
            trailing: PolySettingsSwitch(
              value: inc,
              onChanged: (v) async {
                incognitoOn.value = v;
                try {
                  await setSetting(
                    key: 'incognito',
                    value: v ? '1' : '0',
                  );
                } catch (_) {}
                tick();
              },
            ),
          ),
        ),
        _SettingsRow(
          icon: Icons.lock_person_rounded,
          minimalIcon: PolyIconKind.shield,
          iconColor: ink2,
          title: tr('Visibilidade do perfil'),
          subtitle: tr(
            'Quem vê o perfil, as estatísticas, as playlists e os convites',
          ),
          trailing: PolySettingsButton(
            label: tr('Configurar'),
            onPressed: _openPrivacyDialog,
          ),
        ),
      ],
    );

    final rightCol = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SettingsSection(
          title: tr('Comunidade e ajuda'),
          children: [
            _SettingsRow(
              icon: Icons.group_rounded,
              minimalIcon: PolyIconKind.together,
              iconColor: ink2,
              title: tr('Amigos e pedidos'),
              subtitle: tr('Busca de usuários, amigos e pedidos de amizade'),
              trailing: PolySettingsButton(
                label: tr('Abrir'),
                onPressed: _openFriendsDialog,
              ),
            ),
            _SettingsRow(
              icon: Icons.feedback_outlined,
              minimalIcon: PolyIconKind.feedback,
              iconColor: ink2,
              title: tr('Feedback'),
              subtitle: tr(
                'Relatar um erro, sugerir uma melhoria ou falar com o suporte',
              ),
              trailing: PolySettingsButton(
                label: tr('Escrever'),
                onPressed: () => showDesktopFeedbackDialog(context),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        const FeedbackSettingsCard(),
      ],
    );

    return _buildTwoColSplit(leftCol, rightCol);
  }

  Widget _buildStorageTab(ColorScheme cs) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? const Color(0xFFF6F6F8) : const Color(0xFF111214);
    final ink2 = ink.withValues(alpha: isDark ? 0.56 : 0.58);

    final leftCol = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SettingsSection(
          title: tr('Armazenamento e downloads'),
          children: [
            _SettingsRow(
              icon: Icons.cleaning_services_rounded,
              minimalIcon: PolyIconKind.database,
              iconColor: ink2,
              title: tr('Cache de áudio'),
              subtitle: _loadingStorage
                  ? tr('Calculando...')
                  : _formatCacheStat(_cacheCount, _cacheMb),
              trailing: PolySettingsButton(
                label: tr('Limpar'),
                onPressed: _clearCacheConfirmed,
              ),
            ),
            _SettingsRow(
              icon: Icons.download_done_rounded,
              minimalIcon: PolyIconKind.download,
              iconColor: ink2,
              title: tr('Faixas baixadas'),
              subtitle: _loadingStorage
                  ? tr('Calculando...')
                  : '${_formatCacheStat(_downloadsCount, _downloadsMb)} · Music/Waveform',
              trailing: Wrap(
                spacing: 6,
                runSpacing: 6,
                alignment: WrapAlignment.end,
                children: [
                  PolySettingsButton(
                    label: tr('Abrir'),
                    onPressed: () {
                      final nav = DesktopNavScope.maybeOf(context);
                      if (nav != null) {
                        nav.openPlaylist(downloadsTileId);
                      } else {
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => const DownloadsPage(),
                          ),
                        );
                      }
                    },
                  ),
                  PolySettingsButton(
                    label: tr('Pasta'),
                    onPressed: () async {
                      try {
                        final tracks =
                            await OfflineManager.instance.getDownloadedTracks();
                        final opened = await openMusicFolder(tracks);
                        if (opened != null && mounted) {
                          _snack(
                            tr('Pasta aberta: {p}').replaceAll('{p}', opened),
                          );
                        }
                      } catch (e) {
                        _snack('${tr('Erro')}: $e');
                      }
                    },
                  ),
                  PolySettingsButton(
                    label: tr('Excluir'),
                    danger: true,
                    onPressed: _clearDownloadsConfirmed,
                  ),
                ],
              ),
            ),
            _DesktopAutoDownloadSettingsRows(ink2: ink2),
            if (canOpenYearReview())
              _SettingsRow(
                icon: Icons.auto_awesome_rounded,
                minimalIcon: PolyIconKind.pbCosmic,
                iconColor: ink2,
                title: tr('Retrospectiva de 2026'),
                subtitle: isYearReviewWindowOpen()
                    ? tr('Suas faixas e artistas favoritos e o cartão de 2026')
                    : tr('Prévia da retrospectiva (abre para todos em 31 de dezembro)'),
                trailing: PolySettingsButton(
                  label: tr('Abrir'),
                  onPressed: () => openYearReview(context),
                ),
              ),
            ValueListenableBuilder<int>(
              valueListenable: historyVersion,
              builder: (_, _, _) => _SettingsRow(
                icon: Icons.history_rounded,
                minimalIcon: PolyIconKind.history,
                iconColor: ink2,
                title: tr('Histórico de reprodução'),
                subtitle:
                    '$_listenCount ${plural(_listenCount, 'faixa', 'faixas', 'track', 'tracks')}',
                trailing: PolySettingsButton(
                  label: tr('Limpar'),
                  onPressed: _clearListenHistoryConfirmed,
                ),
              ),
            ),
            _SettingsRow(
              icon: Icons.manage_search_rounded,
              minimalIcon: PolyIconKind.search,
              iconColor: ink2,
              title: tr('Histórico de busca'),
              subtitle:
                  '$_searchCount ${plural(_searchCount, 'busca', 'buscas', 'query', 'queries')}',
              trailing: PolySettingsButton(
                label: tr('Limpar'),
                onPressed: _clearSearchHistoryConfirmed,
              ),
            ),
            _SettingsRow(
              icon: Icons.library_add_rounded,
              minimalIcon: PolyIconKind.importIcon,
              iconColor: ink2,
              title: tr('Importar biblioteca'),
              subtitle: tr('Transferir curtidas e playlists de outros serviços'),
              trailing: PolySettingsButton(
                label: tr('Importar'),
                primary: true,
                onPressed: () => openImport(context),
              ),
            ),
          ],
        ),
      ],
    );

    final rightCol = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SettingsSection(
          title: tr('Sistema'),
          children: [
            _SettingsRow(
              icon: Icons.music_note_rounded,
              minimalIcon: PolyIconKind.download,
              iconColor: ink2,
              title: _versionLabel,
              subtitle: tr('Cliente de desktop para Windows'),
              trailing: PolySettingsButton(
                label: tr('Verificar atualizações'),
                onPressed: _checkForUpdate,
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        const FeedbackSettingsCard(),
      ],
    );

    return _buildTwoColSplit(leftCol, rightCol);
  }
}

String _formatCacheStat(int count, double mb) {
  final size = mb >= 1024
      ? '${(mb / 1024).toStringAsFixed(2)} GB'
      : '${mb.toStringAsFixed(1)} MB';
  return '$count ${plural(count, 'faixa', 'faixas', 'track', 'tracks')} · $size';
}

// ---------------------------------------------------------------------------
// Shared /desktop Settings Panel Building Blocks
// ---------------------------------------------------------------------------

class _SettingsCenterRulePainter extends CustomPainter {
  const _SettingsCenterRulePainter({required this.color});
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final x = size.width / 2.0;
    canvas.drawLine(
      Offset(x, 0),
      Offset(x, size.height),
      Paint()
        ..color = color
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(covariant _SettingsCenterRulePainter oldDelegate) =>
      oldDelegate.color != color;
}

class _SettingsSection extends StatelessWidget {
  const _SettingsSection({
    required this.title,
    required this.children,
  });

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? const Color(0xFFF6F6F8) : const Color(0xFF111214);
    final ink3 = ink.withValues(alpha: isDark ? 0.34 : 0.40);
    final hairline = ink.withValues(alpha: isDark ? 0.09 : 0.11);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(
              title.toUpperCase(),
              style: TextStyle(
                fontSize: 10.2,
                fontWeight: FontWeight.w600,
                letterSpacing: 1.35,
                color: ink3,
              ),
            ),
          ),
        for (var i = 0; i < children.length; i++) ...[
          if (i > 0)
            Divider(
              height: 1,
              thickness: 1,
              color: hairline,
            ),
          children[i],
        ],
      ],
    );
  }
}

class _SettingsRow extends StatelessWidget {
  const _SettingsRow({
    super.key,
    required this.icon,
    required this.iconColor,
    required this.title,
    this.minimalIcon,
    this.subtitle,
    this.trailing,
    this.onTap,
    this.below,
  });

  final IconData icon;
  final PolyIconKind? minimalIcon;
  final Color iconColor;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  final Widget? below;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? const Color(0xFFF6F6F8) : const Color(0xFF111214);
    final ink2 = ink.withValues(alpha: isDark ? 0.54 : 0.58);

    final leadingIcon = SizedBox(
      width: 20,
      height: 20,
      child: Center(
        child: minimalIcon != null
            ? PolyMinimalIcon(
                minimalIcon!,
                size: 17,
                color: ink2,
              )
            : Icon(icon, size: 17, color: ink2),
      ),
    );
    final textBlock = FlowTextVeil(
      padX: 24,
      padY: 12,
      strength: 0.88,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
              color: ink,
            ),
          ),
          if (subtitle != null && subtitle!.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              subtitle!,
              style: TextStyle(
                fontSize: 11.6,
                color: ink2,
              ),
            ),
          ],
        ],
      ),
    );

    final content = Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (trailing == null)
            Row(
              children: [
                leadingIcon,
                const SizedBox(width: 13),
                Expanded(child: textBlock),
              ],
            )
          else
            LayoutBuilder(
              builder: (context, constraints) {
                if (constraints.hasBoundedWidth && constraints.maxWidth < 260) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          leadingIcon,
                          const SizedBox(width: 13),
                          Expanded(child: textBlock),
                        ],
                      ),
                      Padding(
                        padding: const EdgeInsets.only(left: 33, top: 10),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: trailing!,
                        ),
                      ),
                    ],
                  );
                }
                final maxTrailingW = constraints.hasBoundedWidth
                    ? math.max(0.0, constraints.maxWidth - 150.0)
                    : double.infinity;
                return Row(
                  children: [
                    leadingIcon,
                    const SizedBox(width: 13),
                    Expanded(child: textBlock),
                    const SizedBox(width: 12),
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: maxTrailingW),
                      child: trailing!,
                    ),
                  ],
                );
              },
            ),
          ?below,
        ],
      ),
    );

    if (onTap == null) return content;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: content,
      ),
    );
  }
}

class _SegmentedPills<T> extends StatelessWidget {
  const _SegmentedPills({
    required this.value,
    required this.options,
    required this.onChanged,
  });

  final T value;
  final List<({T value, String label, IconData? icon})> options;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: cs.onSurface.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: cs.onSurface.withValues(alpha: 0.09)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final opt in options)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 1),
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => onChanged(opt.value),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  curve: Curves.easeOutCubic,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: value == opt.value
                        ? cs.primary.withValues(alpha: 0.20)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (opt.icon != null) ...[
                        Icon(
                          opt.icon,
                          size: 14,
                          color: value == opt.value
                              ? cs.primary
                              : cs.onSurfaceVariant,
                        ),
                        const SizedBox(width: 5),
                      ],
                      Text(
                        opt.label,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: value == opt.value
                              ? FontWeight.w700
                              : FontWeight.w500,
                          color: value == opt.value
                              ? cs.onSurface
                              : cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ShowcaseArtStrip extends StatelessWidget {
  const _ShowcaseArtStrip({
    required this.tracks,
    required this.selectedArt,
    required this.onSelect,
  });

  final List<Track> tracks;
  final String? selectedArt;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? const Color(0xFFFFFFFF) : const Color(0xFF141416);
    if (tracks.isEmpty) {
      return Text(
        tr('Adicione faixas às curtidas ou ouça música para escolher uma capa'),
        style: TextStyle(
          fontSize: 12,
          color: cs.onSurfaceVariant,
        ),
      );
    }
    return SizedBox(
      height: 58,
      child: ListView.separated(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
        scrollDirection: Axis.horizontal,
        itemCount: tracks.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (_, i) {
          final t = tracks[i];
          final art = t.artwork ?? '';
          final isSel = art.isNotEmpty && art == selectedArt;
          return Tooltip(
            message: t.title,
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => onSelect(art),
              child: Container(
                width: 54,
                height: 54,
                decoration: BoxDecoration(
                  color: isDark
                      ? const Color(0xFF14151A)
                      : const Color(0xFFE6E4DD),
                  borderRadius: BorderRadius.circular(10),
                ),
                foregroundDecoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: isSel ? cs.primary : ink.withValues(alpha: 0.12),
                    width: isSel ? 2.2 : 1,
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: Padding(
                  padding: EdgeInsets.all(isSel ? 1.5 : 0.5),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(isSel ? 8.5 : 9.5),
                    child: SizedBox.expand(
                      child: artImage(art, size: 54),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Desktop Dialogs inside Settings
// ---------------------------------------------------------------------------

Widget _buildSettingsDialog(
  BuildContext context, {
  required double maxWidth,
  double? maxHeight,
  required Widget child,
}) {
  final isDark = Theme.of(context).brightness == Brightness.dark;
  final bg = isDark ? const Color(0xFF000000) : const Color(0xFFF4F3EE);
  final border = isDark
      ? Colors.white.withValues(alpha: 0.13)
      : const Color(0xFF101012).withValues(alpha: 0.12);
  return Theme(
    data: desktopSolidDialogTheme(context),
    child: Dialog(
      backgroundColor: bg,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: border, width: 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: maxWidth,
          maxHeight: maxHeight ?? double.infinity,
        ),
        child: Padding(
          padding: const EdgeInsets.all(22),
          child: child,
        ),
      ),
    ),
  );
}

/// The sources of the lyrics, tried from top to bottom.
class LyricSourcesDialog extends StatefulWidget {
  const LyricSourcesDialog({super.key});

  @override
  State<LyricSourcesDialog> createState() => _LyricSourcesDialogState();
}

class _LyricSourcesDialogState extends State<LyricSourcesDialog> {
  bool _changed = false;

  @override
  void initState() {
    super.initState();
    unawaited(loadLyricSources());
  }

  @override
  void dispose() {
    // Once for the whole visit: each search asks every source again.
    if (_changed) unawaited(refetchAllLyrics());
    super.dispose();
  }

  Future<void> _edit(void Function(LyricSourceList list) change) async {
    final list = [...lyricSources.value];
    change(list);
    _changed = true;
    try {
      await saveLyricSources(list);
    } catch (e) {
      debugPrint('lyric sources: $e');
    }
  }

  String _kind(LyricKind kind) => switch (kind) {
        LyricKind.syllable => tr('por sílaba'),
        LyricKind.word => tr('por palavra'),
        LyricKind.line => tr('por linha'),
        LyricKind.plain => tr('sem tempo'),
      };

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? const Color(0xFFF6F6F8) : const Color(0xFF111214);
    final ink2 = ink.withValues(alpha: isDark ? 0.56 : 0.62);
    return _buildSettingsDialog(
      context,
      maxWidth: 480,
      maxHeight: 640,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  tr('Fontes das letras'),
                  style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                ),
              ),
              IconButton(
                tooltip: tr('Fechar'),
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close_rounded, size: 20),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            tr('Tentadas nesta ordem. Desligue uma para pulá-la; "Outra letra", no painel da letra, troca a fonte de uma única música.'),
            style: TextStyle(fontSize: 12.5, height: 1.4, color: ink2),
          ),
          const SizedBox(height: 12),
          Flexible(
            child: ValueListenableBuilder<LyricSourceList>(
              valueListenable: lyricSources,
              builder: (_, list, _) => ListView.builder(
                itemCount: list.length,
                itemBuilder: (_, i) {
                  final (source, on) = list[i];
                  final name = tr(source.name);
                  void move(int by) => _edit((l) => l.insert(i + by, l.removeAt(i)));
                  return Padding(
                    key: ValueKey(source.key),
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      children: [
                        Semantics(
                          label: '$name, ${_kind(source.kind)}',
                          toggled: on,
                          child: PolySettingsSwitch(
                            value: on,
                            onChanged: (v) => _edit((l) => l[i] = (source, v)),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text.rich(
                            TextSpan(
                              text: name,
                              children: [
                                TextSpan(
                                  text: '  ${_kind(source.kind)}',
                                  style: TextStyle(fontSize: 11.6, color: ink2, fontWeight: FontWeight.w400),
                                ),
                              ],
                            ),
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: on ? ink : ink2,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: tr('Subir'),
                          onPressed: i == 0 ? null : () => move(-1),
                          icon: const Icon(Icons.arrow_upward_rounded, size: 17),
                        ),
                        IconButton(
                          tooltip: tr('Descer'),
                          onPressed: i == list.length - 1 ? null : () => move(1),
                          icon: const Icon(Icons.arrow_downward_rounded, size: 17),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DesktopColorPickerDialog extends StatefulWidget {
  const _DesktopColorPickerDialog({
    required this.title,
    required this.initialColor,
  });

  final String title;
  final Color initialColor;

  @override
  State<_DesktopColorPickerDialog> createState() =>
      _DesktopColorPickerDialogState();
}

class _DesktopColorPickerDialogState extends State<_DesktopColorPickerDialog> {
  static const double _wheelSize = 208.0;
  static const List<Color> _wheelHueColors = <Color>[
    Color(0xFFFF0000),
    Color(0xFFFFFF00),
    Color(0xFF00FF00),
    Color(0xFF00FFFF),
    Color(0xFF0000FF),
    Color(0xFFFF00FF),
    Color(0xFFFF0000),
  ];

  late Color _color = widget.initialColor;
  late final TextEditingController _hex = TextEditingController(
    text: colorToHex(widget.initialColor).replaceFirst('#', '').toUpperCase(),
  );
  double _hue = 0;
  double _sat = 0.8;
  double _val = 0.9;

  @override
  void initState() {
    super.initState();
    final hsv = HSVColor.fromColor(widget.initialColor);
    _hue = hsv.hue;
    _sat = hsv.saturation;
    _val = hsv.value;
  }

  @override
  void dispose() {
    _hex.dispose();
    super.dispose();
  }

  void _fromHsv() {
    final c = HSVColor.fromAHSV(1, _hue, _sat, _val).toColor();
    final cleanHex = colorToHex(c).replaceFirst('#', '').toUpperCase();
    setState(() {
      _color = c;
      _hex.value = TextEditingValue(
        text: cleanHex,
        selection: TextSelection.collapsed(offset: cleanHex.length),
      );
    });
  }

  void _pickFromWheel(Offset p) {
    const r = _wheelSize / 2.0;
    final dx = p.dx - r;
    final dy = p.dy - r;
    _hue = (math.atan2(dy, dx) * 180.0 / math.pi + 360.0) % 360.0;
    _sat = (math.sqrt(dx * dx + dy * dy) / r).clamp(0.0, 1.0);
    if (_val < 0.15) _val = 1.0;
    _fromHsv();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? const Color(0xFFFFFFFF) : const Color(0xFF141416);
    const r = _wheelSize / 2.0;
    final rad = _hue * math.pi / 180.0;
    final thumbX = r + math.cos(rad) * _sat * r;
    final thumbY = r + math.sin(rad) * _sat * r;
    final fullBrightColor = HSVColor.fromAHSV(1.0, _hue, _sat, 1.0).toColor();

    return _buildSettingsDialog(
      context,
      maxWidth: 400,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  widget.title,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              IconButton(
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close_rounded, size: 20),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Center(
            child: RepaintBoundary(
              child: SizedBox.square(
                dimension: _wheelSize,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onPanDown: (d) => _pickFromWheel(d.localPosition),
                  onPanUpdate: (d) => _pickFromWheel(d.localPosition),
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Positioned.fill(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            gradient: const SweepGradient(
                              colors: _wheelHueColors,
                            ),
                            border: Border.all(
                              color: ink.withValues(alpha: 0.16),
                            ),
                          ),
                          child: DecoratedBox(
                            decoration: const BoxDecoration(
                              shape: BoxShape.circle,
                              gradient: RadialGradient(
                                colors: [Colors.white, Color(0x00FFFFFF)],
                              ),
                            ),
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: Colors.black.withValues(
                                  alpha: (1.0 - _val).clamp(0.0, 0.92),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        left: thumbX - 12,
                        top: thumbY - 12,
                        child: IgnorePointer(
                          child: Container(
                            width: 24,
                            height: 24,
                            decoration: BoxDecoration(
                              color: _color,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: Colors.white,
                                width: 2.5,
                              ),
                              boxShadow: const [
                                BoxShadow(
                                  color: Colors.black54,
                                  blurRadius: 6,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 14),
          SizedBox(
            height: 24,
            child: LayoutBuilder(
              builder: (context, c) {
                final w = math.max(1.0, c.maxWidth);
                void setValAt(Offset p) {
                  _val = (p.dx / w).clamp(0.08, 1.0);
                  _fromHsv();
                }

                final vx = _val.clamp(0.0, 1.0) * w;
                return GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onPanDown: (d) => setValAt(d.localPosition),
                  onPanUpdate: (d) => setValAt(d.localPosition),
                  child: Stack(
                    alignment: Alignment.centerLeft,
                    children: [
                      Container(
                        height: 14,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          gradient: LinearGradient(
                            colors: [
                              const Color(0xFF141418),
                              fullBrightColor,
                            ],
                          ),
                          border: Border.all(
                            color: ink.withValues(alpha: 0.14),
                          ),
                        ),
                      ),
                      Positioned(
                        left: (vx - 11).clamp(0.0, math.max(0.0, w - 22)),
                        child: IgnorePointer(
                          child: Container(
                            width: 22,
                            height: 22,
                            decoration: BoxDecoration(
                              color: _color,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: Colors.white,
                                width: 2.4,
                              ),
                              boxShadow: const [
                                BoxShadow(
                                  color: Colors.black54,
                                  blurRadius: 4,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: _color,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: cs.outlineVariant.withValues(alpha: 0.45),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _hex,
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(
                      RegExp(r'[#0-9a-fA-F]'),
                    ),
                    LengthLimitingTextInputFormatter(7),
                  ],
                  decoration: InputDecoration(
                    prefixText: '#',
                    labelText: 'HEX',
                    isDense: true,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: _color, width: 1.8),
                    ),
                  ),
                  onChanged: (raw) {
                    final clean = raw.replaceFirst('#', '').trim();
                    final parsed = parseHexColor('#$clean');
                    if (parsed != null) {
                      final hsv = HSVColor.fromColor(parsed);
                      setState(() {
                        _color = parsed;
                        _hue = hsv.hue;
                        _sat = hsv.saturation;
                        _val = hsv.value;
                      });
                    }
                  },
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filledTonal(
                tooltip: tr('Conta-gotas'),
                onPressed: () async {
                  try {
                    final picked = await openScreenOrImagePipette(
                      context,
                      initial: _color,
                    );
                    if (picked != null && mounted) {
                      final hsv = HSVColor.fromColor(picked);
                      final hex = colorToHex(picked)
                          .replaceFirst('#', '')
                          .toUpperCase();
                      setState(() {
                        _color = picked;
                        _hue = hsv.hue;
                        _sat = hsv.saturation;
                        _val = hsv.value;
                        _hex.value = TextEditingValue(
                          text: hex,
                          selection: TextSelection.collapsed(offset: hex.length),
                        );
                      });
                    }
                  } catch (_) {}
                },
                icon: const Icon(Icons.colorize_rounded, size: 18),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(tr('Cancelar')),
              ),
              const SizedBox(width: 8),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: _color,
                  foregroundColor: contrastingOnColor(_color),
                ),
                onPressed: () => Navigator.of(context).pop(_color),
                child: Text(tr('Aplicar')),
              ),
            ],
          ),
        ],
        ),
      ),
    );
  }
}

class DesktopKeybindsDialog extends StatefulWidget {
  const DesktopKeybindsDialog({super.key, this.onQuitApp});

  final VoidCallback? onQuitApp;

  @override
  State<DesktopKeybindsDialog> createState() => _DesktopKeybindsDialogState();
}

sealed class _KeybindCaptureTarget {
  const _KeybindCaptureTarget();
}

class _GlobalCaptureTarget extends _KeybindCaptureTarget {
  const _GlobalCaptureTarget(this.action);
  final GlobalHotkeyAction action;

  @override
  bool operator ==(Object other) =>
      other is _GlobalCaptureTarget && other.action == action;

  @override
  int get hashCode => action.hashCode;
}

class _LocalCaptureTarget extends _KeybindCaptureTarget {
  const _LocalCaptureTarget(this.action);
  final LocalHotkeyAction action;

  @override
  bool operator ==(Object other) =>
      other is _LocalCaptureTarget && other.action == action;

  @override
  int get hashCode => action.hashCode;
}

class _DesktopKeybindsDialogState extends State<DesktopKeybindsDialog> {
  _KeybindCaptureTarget? _capturing;
  bool _handlerInstalled = false;
  bool _nativeSuspended = false;

  @override
  void initState() {
    super.initState();
    unawaited(DesktopLocalHotkeys.instance.ensureLoaded());
  }

  @override
  void dispose() {
    _stopCapture(restoreNative: true);
    super.dispose();
  }

  void _startCapture(_KeybindCaptureTarget target) {
    if (_capturing == target) {
      _stopCapture(restoreNative: true);
      return;
    }
    if (!_handlerInstalled) {
      HardwareKeyboard.instance.addHandler(_onCaptureKeyEvent);
      _handlerInstalled = true;
    }
    if (!_nativeSuspended) {
      _nativeSuspended = true;
      unawaited(WinPlatformService.instance.suspendGlobalHotkeysForCapture(true));
    }
    setState(() => _capturing = target);
  }

  Future<void> _resumeNativeHotkeysIfSuspended() async {
    if (!_nativeSuspended) return;
    _nativeSuspended = false;
    await WinPlatformService.instance.suspendGlobalHotkeysForCapture(false);
  }

  void _stopCapture({required bool restoreNative}) {
    if (_handlerInstalled) {
      HardwareKeyboard.instance.removeHandler(_onCaptureKeyEvent);
      _handlerInstalled = false;
    }
    if (restoreNative && _nativeSuspended) {
      _nativeSuspended = false;
      unawaited(WinPlatformService.instance.suspendGlobalHotkeysForCapture(false));
    }
    if (_capturing != null && mounted) {
      setState(() => _capturing = null);
    } else {
      _capturing = null;
    }
  }

  bool _onCaptureKeyEvent(KeyEvent event) {
    final target = _capturing;
    if (target == null) return false;
    if (event is KeyRepeatEvent) return true;
    if (event is! KeyDownEvent) return false;

    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _stopCapture(restoreNative: true);
      return true;
    }
    if (isModifierOnlyKey(event.logicalKey)) {
      return true;
    }

    final hw = HardwareKeyboard.instance;
    final combo = comboFromKeyEvent(
      event,
      ctrl: hw.isControlPressed,
      alt: hw.isAltPressed,
      shift: hw.isShiftPressed,
      meta: hw.isMetaPressed,
    );
    if (combo == null) return true;

    if (target is _GlobalCaptureTarget) {
      _stopCapture(restoreNative: false);
      unawaited(() async {
        await WinPlatformService.instance.setGlobalHotkeyBinding(
          target.action,
          combo,
        );
        await _resumeNativeHotkeysIfSuspended();
      }());
    } else if (target is _LocalCaptureTarget) {
      _stopCapture(restoreNative: true);
      unawaited(DesktopLocalHotkeys.instance.setBinding(target.action, combo));
    }
    return true;
  }

  Widget _buildSectionHeader({
    required String title,
    required String subtitle,
    required Color ink,
    Widget? trailing,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontFamily: 'Onest',
                  fontSize: 13.8,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.15,
                  color: ink,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: TextStyle(
                  fontFamily: 'Onest',
                  fontSize: 11.8,
                  fontWeight: FontWeight.w400,
                  color: ink.withValues(alpha: 0.56),
                ),
              ),
            ],
          ),
        ),
        if (trailing != null) ...[
          const SizedBox(width: 12),
          trailing,
        ],
      ],
    );
  }

  Widget _buildBindRow({
    required Key rowKey,
    required String label,
    required DesktopHotkeyCombo? combo,
    required bool capturing,
    required bool enabled,
    required bool osConflict,
    required VoidCallback onTapCapture,
    required VoidCallback? onClear,
    required bool isDark,
    required Color ink,
    required Color accent,
  }) {
    return Padding(
      key: rowKey,
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Opacity(
        opacity: enabled ? 1.0 : 0.55,
        child: Row(
          children: [
            Expanded(
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onTapCapture,
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          label,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: 'Onest',
                            fontSize: 13.2,
                            fontWeight: FontWeight.w500,
                            color: ink.withValues(alpha: 0.88),
                          ),
                        ),
                      ),
                      if (osConflict) ...[
                        const SizedBox(width: 8),
                        Tooltip(
                          message: tr('A combinação está em uso por outro programa ou pelo Windows'),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2.5,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFFF9800).withValues(
                                alpha: isDark ? 0.16 : 0.14,
                              ),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: const Color(0xFFFF9800).withValues(
                                  alpha: isDark ? 0.44 : 0.50,
                                ),
                                width: 1,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.warning_amber_rounded,
                                  size: 12,
                                  color: Color(0xFFFF9800),
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  tr('Em uso pelo sistema'),
                                  style: TextStyle(
                                    fontFamily: 'Onest',
                                    fontSize: 10.8,
                                    fontWeight: FontWeight.w600,
                                    color: isDark
                                        ? const Color(0xFFFFB74D)
                                        : const Color(0xFFE65100),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            _InteractiveKeycapChip(
              label: capturing
                  ? tr('Pressione uma tecla…')
                  : (combo?.label ?? tr('Não definido')),
              capturing: capturing,
              empty: !capturing && combo == null,
              conflict: osConflict,
              isDark: isDark,
              ink: ink,
              accent: accent,
              onTap: onTapCapture,
            ),
            if (combo != null && !capturing) ...[
              const SizedBox(width: 6),
              Tooltip(
                message: tr('Limpar'),
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: Material(
                    color: ink.withValues(alpha: isDark ? 0.06 : 0.05),
                    shape: const CircleBorder(),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: onClear,
                      child: SizedBox.square(
                        dimension: 24,
                        child: Center(
                          child: Icon(
                            Icons.close_rounded,
                            size: 13.5,
                            color: ink.withValues(alpha: 0.65),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ] else
              const SizedBox(width: 30),
          ],
        ),
      ),
    );
  }

  Widget _buildResetButton({
    required Key buttonKey,
    required VoidCallback onPressed,
    required bool isDark,
    required Color ink,
  }) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: Material(
        color: ink.withValues(alpha: isDark ? 0.06 : 0.055),
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: buttonKey,
          onTap: onPressed,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5.5),
            child: Text(
              tr('Restaurar padrão'),
              style: TextStyle(
                fontFamily: 'Onest',
                fontSize: 11.6,
                fontWeight: FontWeight.w600,
                color: ink.withValues(alpha: 0.78),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final ink = isDark ? Colors.white : const Color(0xFF101012);
    final hairline = ink.withValues(alpha: isDark ? 0.08 : 0.09);
    final sectionBg = isDark
        ? Colors.white.withValues(alpha: 0.035)
        : Colors.black.withValues(alpha: 0.025);
    final accent = theme.colorScheme.primary;
    final winSvc = WinPlatformService.instance;
    final localSvc = DesktopLocalHotkeys.instance;

    return _buildSettingsDialog(
      context,
      maxWidth: 548,
      maxHeight: 680,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              PolyMinimalIcon(
                PolyIconKind.keyboard,
                size: 18,
                color: ink.withValues(alpha: 0.74),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  tr('Atalhos de teclado'),
                  style: TextStyle(
                    fontFamily: 'Onest',
                    fontSize: 17.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.3,
                    color: ink,
                  ),
                ),
              ),
              Material(
                color: ink.withValues(alpha: isDark ? 0.06 : 0.05),
                shape: const CircleBorder(),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () => Navigator.of(context).pop(),
                  child: SizedBox.square(
                    dimension: 30,
                    child: Center(
                      child: Icon(
                        Icons.close_rounded,
                        size: 16,
                        color: ink.withValues(alpha: 0.72),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (_capturing != null) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              decoration: BoxDecoration(
                color: accent.withValues(alpha: isDark ? 0.16 : 0.11),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: accent.withValues(alpha: isDark ? 0.45 : 0.40),
                ),
              ),
              child: Row(
                children: [
                  Icon(Icons.keyboard_rounded, size: 15, color: accent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      tr('Pressione qualquer tecla ou combinação (Esc — cancelar)'),
                      style: TextStyle(
                        fontFamily: 'Onest',
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: ink.withValues(alpha: 0.92),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 14),
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // ── Global Hotkeys Section ─────────────────────────
                  Container(
                    padding: const EdgeInsets.fromLTRB(14, 13, 14, 12),
                    decoration: BoxDecoration(
                      color: sectionBg,
                      borderRadius: BorderRadius.circular(13),
                      border: Border.all(color: hairline, width: 1),
                    ),
                    child: ValueListenableBuilder<bool>(
                      valueListenable: winSvc.globalHotkeys,
                      builder: (_, enabled, _) => ValueListenableBuilder<
                          Map<GlobalHotkeyAction, DesktopHotkeyCombo?>>(
                        valueListenable: winSvc.globalHotkeyBindings,
                        builder: (_, bindings, _) => ValueListenableBuilder<
                            Map<GlobalHotkeyAction, bool>>(
                          valueListenable: winSvc.globalHotkeyStatus,
                          builder: (_, statusMap, _) => Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _buildSectionHeader(
                                title: tr('Teclas globais (funcionam fora da janela)'),
                                subtitle: tr(
                                  'Funcionam mesmo com a janela minimizada ou inativa',
                                ),
                                ink: ink,
                                trailing: PolySettingsSwitch(
                                  key: const Key('global_hotkeys_master_switch'),
                                  value: enabled,
                                  onChanged: (v) {
                                    _stopCapture(restoreNative: false);
                                    unawaited(() async {
                                      await _resumeNativeHotkeysIfSuspended();
                                      await winSvc.setGlobalHotkeys(v);
                                    }());
                                  },
                                ),
                              ),
                              const SizedBox(height: 10),
                              Container(height: 1, color: hairline),
                              for (var i = 0;
                                  i < GlobalHotkeyAction.values.length;
                                  i++) ...[
                                if (i > 0) Container(height: 1, color: hairline),
                                Builder(
                                  builder: (_) {
                                    final action = GlobalHotkeyAction.values[i];
                                    final combo = bindings[action];
                                    final target = _GlobalCaptureTarget(action);
                                    final conflict = enabled &&
                                        combo != null &&
                                        statusMap[action] == false;
                                    return _buildBindRow(
                                      rowKey: Key('global_bind_${action.id}'),
                                      label: tr(action.ruLabel),
                                      combo: combo,
                                      capturing: _capturing == target,
                                      enabled: enabled,
                                      osConflict: conflict,
                                      onTapCapture: () => _startCapture(target),
                                      onClear: () {
                                        _stopCapture(restoreNative: false);
                                        unawaited(() async {
                                          await _resumeNativeHotkeysIfSuspended();
                                          await winSvc.setGlobalHotkeyBinding(
                                            action,
                                            null,
                                          );
                                        }());
                                      },
                                      isDark: isDark,
                                      ink: ink,
                                      accent: accent,
                                    );
                                  },
                                ),
                              ],
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      tr('As teclas de mídia do teclado funcionam automaticamente'),
                                      style: TextStyle(
                                        fontFamily: 'Onest',
                                        fontSize: 11.2,
                                        color: ink.withValues(alpha: 0.48),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  _buildResetButton(
                                    buttonKey: const Key(
                                      'global_hotkeys_reset_btn',
                                    ),
                                    onPressed: () {
                                      _stopCapture(restoreNative: false);
                                      unawaited(() async {
                                        await _resumeNativeHotkeysIfSuspended();
                                        await winSvc
                                            .resetGlobalHotkeyBindings();
                                      }());
                                    },
                                    isDark: isDark,
                                    ink: ink,
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  // ── In-App Hotkeys Section ─────────────────────────
                  Container(
                    padding: const EdgeInsets.fromLTRB(14, 13, 14, 12),
                    decoration: BoxDecoration(
                      color: sectionBg,
                      borderRadius: BorderRadius.circular(13),
                      border: Border.all(color: hairline, width: 1),
                    ),
                    child: ValueListenableBuilder<
                        Map<LocalHotkeyAction, DesktopHotkeyCombo?>>(
                      valueListenable: localSvc.bindings,
                      builder: (_, bindings, _) => Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _buildSectionHeader(
                            title: tr('Na janela do aplicativo'),
                            subtitle: tr('Clique em uma tecla para redefinir'),
                            ink: ink,
                            trailing: _buildResetButton(
                              buttonKey: const Key('local_hotkeys_reset_btn'),
                              onPressed: () {
                                _stopCapture(restoreNative: true);
                                unawaited(localSvc.resetDefaults());
                              },
                              isDark: isDark,
                              ink: ink,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Container(height: 1, color: hairline),
                          for (var i = 0;
                              i < LocalHotkeyAction.values.length;
                              i++) ...[
                            if (i > 0) Container(height: 1, color: hairline),
                            Builder(
                              builder: (_) {
                                final action = LocalHotkeyAction.values[i];
                                final combo = bindings[action];
                                final target = _LocalCaptureTarget(action);
                                return _buildBindRow(
                                  rowKey: Key('local_bind_${action.id}'),
                                  label: tr(action.ruLabel),
                                  combo: combo,
                                  capturing: _capturing == target,
                                  enabled: true,
                                  osConflict: false,
                                  onTapCapture: () => _startCapture(target),
                                  onClear: () {
                                    _stopCapture(restoreNative: true);
                                    unawaited(
                                      localSvc.setBinding(action, null),
                                    );
                                  },
                                  isDark: isDark,
                                  ink: ink,
                                  accent: accent,
                                );
                              },
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                    Container(
                      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                      decoration: BoxDecoration(
                        color: sectionBg,
                        borderRadius: BorderRadius.circular(13),
                        border: Border.all(color: hairline, width: 1),
                      ),
                      child: ValueListenableBuilder<bool>(
                        valueListenable: winSvc.closeToTray,
                        builder: (_, trayOn, _) => _buildSectionHeader(
                          title: tr('Minimizar para a bandeja ao fechar'),
                          subtitle: tr(
                            'A música continua tocando em segundo plano ao clicar no X',
                          ),
                          ink: ink,
                          trailing: PolySettingsSwitch(
                            key: const Key('close_to_tray_switch'),
                            value: trayOn,
                            onChanged: (v) {
                              tick();
                              unawaited(winSvc.setCloseToTray(v));
                            },
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              if (widget.onQuitApp != null)
                Material(
                  color: const Color(0xFFE25C5C).withValues(
                    alpha: isDark ? 0.12 : 0.10,
                  ),
                  shape: StadiumBorder(
                    side: BorderSide(
                      color: const Color(0xFFE25C5C).withValues(alpha: 0.30),
                      width: 1,
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () {
                      _stopCapture(restoreNative: true);
                      widget.onQuitApp?.call();
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      child: Text(
                        tr('Sair do aplicativo'),
                        style: const TextStyle(
                          fontFamily: 'Onest',
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFFE25C5C),
                        ),
                      ),
                    ),
                  ),
                ),
              const Spacer(),
              Material(
                color: isDark ? Colors.white : const Color(0xFF101012),
                shape: const StadiumBorder(),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => Navigator.of(context).pop(),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 9,
                    ),
                    child: Text(
                      tr('Fechar'),
                      style: TextStyle(
                        fontFamily: 'Onest',
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: isDark ? Colors.black : Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _InteractiveKeycapChip extends StatefulWidget {
  const _InteractiveKeycapChip({
    required this.label,
    required this.capturing,
    required this.empty,
    required this.conflict,
    required this.isDark,
    required this.ink,
    required this.accent,
    required this.onTap,
  });

  final String label;
  final bool capturing;
  final bool empty;
  final bool conflict;
  final bool isDark;
  final Color ink;
  final Color accent;
  final VoidCallback onTap;

  @override
  State<_InteractiveKeycapChip> createState() => _InteractiveKeycapChipState();
}

class _InteractiveKeycapChipState extends State<_InteractiveKeycapChip> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final bg = widget.capturing
        ? widget.accent.withValues(alpha: widget.isDark ? 0.22 : 0.14)
        : (_hovered
            ? (widget.isDark
                ? Colors.white.withValues(alpha: 0.11)
                : Colors.black.withValues(alpha: 0.06))
            : (widget.isDark
                ? Colors.white.withValues(alpha: 0.055)
                : Colors.white));
    final border = widget.capturing
        ? widget.accent.withValues(alpha: 0.85)
        : (widget.conflict
            ? const Color(0xFFFF9800).withValues(alpha: 0.65)
            : (_hovered
                ? widget.ink.withValues(alpha: widget.isDark ? 0.30 : 0.28)
                : widget.ink.withValues(alpha: widget.isDark ? 0.14 : 0.13)));
    final textColor = widget.capturing
        ? (widget.isDark ? Colors.white : widget.accent)
        : (widget.empty
            ? widget.ink.withValues(alpha: 0.42)
            : widget.ink.withValues(alpha: 0.92));

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(7),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: widget.onTap,
          borderRadius: BorderRadius.circular(7),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            constraints: const BoxConstraints(minWidth: 74),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(7),
              border: Border.all(
                color: border,
                width: widget.capturing ? 1.4 : 1,
              ),
            ),
            child: Text(
              widget.label,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: widget.capturing || widget.empty ? 11.4 : 11.8,
                fontWeight: FontWeight.w600,
                fontFamily: widget.capturing || widget.empty ? 'Onest' : 'monospace',
                color: textColor,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DesktopWaveBansDialog extends StatelessWidget {
  const _DesktopWaveBansDialog();

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? const Color(0xFFFFFFFF) : const Color(0xFF141416);
    return _buildSettingsDialog(
      context,
      maxWidth: 460,
      maxHeight: 520,
      child: ValueListenableBuilder<List<WaveBanEntry>>(
            valueListenable: waveBans,
            builder: (_, bans, _) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(Icons.block_rounded, size: 20),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        tr('Artistas ocultos'),
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close_rounded, size: 20),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                if (bans.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 28),
                    child: Center(
                      child: Text(
                        tr('Você não ocultou ninguém da Minha Onda'),
                        style: TextStyle(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                  )
                else
                  Flexible(
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: bans.length,
                      separatorBuilder: (_, _) => Divider(
                        height: 1,
                        color: ink.withValues(alpha: isDark ? 0.08 : 0.10),
                      ),
                      itemBuilder: (_, i) {
                        final entry = bans[i];
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(entry.name),
                          trailing: TextButton(
                            onPressed: () async {
                              try {
                                await unbanWaveArtist(
                                  entry.ak,
                                  artist: entry.name,
                                );
                              } catch (_) {
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        tr('Não deu certo — verifique a internet'),
                                      ),
                                    ),
                                  );
                                }
                              }
                            },
                            child: Text(tr('Restaurar')),
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
    );
  }
}

class _SoloistKeyDialog extends StatefulWidget {
  const _SoloistKeyDialog();

  @override
  State<_SoloistKeyDialog> createState() => _SoloistKeyDialogState();
}

class _SoloistKeyDialogState extends State<_SoloistKeyDialog> {
  final _ctrl = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    var ok = false;
    try {
      ok = await SoloistService.instance.saveKey(_ctrl.text.trim());
    } catch (_) {}
    if (!mounted) return;
    if (ok) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _saving = false;
      _error = tr('Não foi possível salvar. Copie a chave inteira, sem espaços');
    });
  }

  @override
  Widget build(BuildContext context) {
    return _buildSettingsDialog(
      context,
      maxWidth: 420,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            tr('Chave de API do Soloist'),
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _ctrl,
            autofocus: true,
            obscureText: true,
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(
              labelText: tr('Chave de API'),
              errorText: _error,
              errorMaxLines: 2,
              border: const OutlineInputBorder(),
              isDense: true,
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              TextButton(
                onPressed: () => launchUrl(
                  Uri.parse('https://developer.spotify.com/dashboard/soloist'),
                  mode: LaunchMode.externalApplication,
                ),
                child: Text(tr('Criar chave')),
              ),
              const Spacer(),
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(tr('Cancelar')),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: _saving ? null : _submit,
                child: Text(tr('Salvar')),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _DesktopWasapiDialog extends StatelessWidget {
  const _DesktopWasapiDialog({
    required this.title,
    required this.devices,
    required this.selectedName,
    required this.onSelect,
  });

  final String title;
  final List<String> devices;
  final String? selectedName;
  final Future<void> Function(String?) onSelect;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? const Color(0xFFFFFFFF) : const Color(0xFF141416);
    final options = <String?>[null, ...devices];
    return _buildSettingsDialog(
      context,
      maxWidth: 480,
      maxHeight: 520,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
              Row(
                children: [
                  const Icon(Icons.speaker_rounded, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      title,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded, size: 20),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: options.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 6),
                  itemBuilder: (_, i) {
                    final name = options[i];
                    final active = name == selectedName;
                    return InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () async {
                        try {
                          await onSelect(name);
                        } finally {
                          if (context.mounted) Navigator.of(context).pop();
                        }
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          color: active
                              ? cs.primary.withValues(alpha: isDark ? 0.16 : 0.10)
                              : ink.withValues(alpha: isDark ? 0.04 : 0.035),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: active
                                ? cs.primary.withValues(alpha: 0.6)
                                : ink.withValues(alpha: isDark ? 0.09 : 0.11),
                          ),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                name ?? tr('Padrão do sistema'),
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            if (active)
                              Icon(Icons.check_rounded, color: cs.primary),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
    );
  }
}

class _DesktopPrivacyDialog extends StatefulWidget {
  const _DesktopPrivacyDialog();

  @override
  State<_DesktopPrivacyDialog> createState() => _DesktopPrivacyDialogState();
}

class _DesktopPrivacyDialogState extends State<_DesktopPrivacyDialog> {
  bool _loading = true;
  bool _saving = false;
  ProfilePrivacy _priv = const ProfilePrivacy();
  NotifyPrefs? _notify;
  Friends _friends = Friends(const [], const [], const []);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_inWidgetTest) {
      setState(() => _loading = false);
      return;
    }
    try {
      final p = await loadPrivacy();
      NotifyPrefs? np;
      try {
        np = await loadNotifyPrefs();
      } catch (_) {}
      Friends fr = Friends(const [], const [], const []);
      try {
        fr = await loadFriends();
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        _priv = p;
        _notify = np;
        _friends = fr;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await savePrivacy(_priv);
      if (_notify != null) {
        await saveNotifyPrefs(_notify!);
      }
      if (!mounted) return;
      Navigator.of(context).pop();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${tr('Erro')}: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _visRow(String label, Vis value, ValueChanged<Vis> onChanged) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(child: Text(label, style: const TextStyle(fontSize: 13.5))),
          _SegmentedPills<Vis>(
            value: value,
            options: [
              (value: Vis.everyone, label: tr('Todos'), icon: null),
              (value: Vis.friends, label: tr('Amigos'), icon: null),
              (value: Vis.nobody, label: tr('Ninguém'), icon: null),
            ],
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return _buildSettingsDialog(
      context,
      maxWidth: 560,
      maxHeight: 640,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
              Row(
                children: [
                  const Icon(Icons.lock_person_rounded, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      tr('Configurações de privacidade'),
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded, size: 20),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 40),
                  child: Center(child: PolyLiquidLoader()),
                )
              else
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _visRow(
                          tr('Status de atividade'),
                          _priv.activity,
                          (v) => setState(
                            () => _priv = _priv.copyWith(activity: v),
                          ),
                        ),
                        _visRow(
                          tr('Estatísticas'),
                          _priv.stats,
                          (v) => setState(
                            () => _priv = _priv.copyWith(stats: v),
                          ),
                        ),
                        _visRow(
                          tr('Vitrine'),
                          _priv.showcase,
                          (v) => setState(
                            () => _priv = _priv.copyWith(showcase: v),
                          ),
                        ),
                        _visRow(
                          tr('Playlists'),
                          _priv.playlists,
                          (v) => setState(
                            () => _priv = _priv.copyWith(playlists: v),
                          ),
                        ),
                        _visRow(
                          tr('Amigos e seguindo'),
                          _priv.social,
                          (v) => setState(
                            () => _priv = _priv.copyWith(social: v),
                          ),
                        ),
                        _visRow(
                          tr('Artistas seguidos'),
                          _priv.follows,
                          (v) => setState(
                            () => _priv = _priv.copyWith(follows: v),
                          ),
                        ),
                        _visRow(
                          tr('Comentários'),
                          _priv.comments,
                          (v) => setState(
                            () => _priv = _priv.copyWith(comments: v),
                          ),
                        ),
                        _visRow(
                          tr('Data de cadastro'),
                          _priv.joined,
                          (v) => setState(
                            () => _priv = _priv.copyWith(joined: v),
                          ),
                        ),
                        if (_notify != null) ...[
                          const SizedBox(height: 12),
                          Divider(
                            color: Theme.of(context)
                                .colorScheme
                                .onSurface
                                .withValues(alpha: 0.10),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            tr('Convites para ouvir junto'),
                            style: const TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 8),
                          _SegmentedPills<String>(
                            value: _notify!.lobbyInvitePrivacy,
                            options: [
                              (
                                value: 'friends',
                                label: tr('Amigos'),
                                icon: null
                              ),
                              (
                                value: 'exceptions',
                                label: tr('Exceções'),
                                icon: null
                              ),
                              (value: 'nobody', label: tr('Ninguém'), icon: null),
                            ],
                            onChanged: (mode) => setState(
                              () => _notify!.lobbyInvitePrivacy = mode,
                            ),
                          ),
                          if (_notify!.lobbyInvitePrivacy == 'exceptions') ...[
                            const SizedBox(height: 10),
                            _SegmentedPills<String>(
                              value: _notify!.lobbyInviteExceptions.mode,
                              options: [
                                (
                                  value: 'disallow',
                                  label: tr('Todos, exceto'),
                                  icon: null
                                ),
                                (
                                  value: 'allow',
                                  label: tr('Somente selecionados'),
                                  icon: null
                                ),
                              ],
                              onChanged: (m) => setState(
                                () => _notify!.lobbyInviteExceptions.mode = m,
                              ),
                            ),
                            if (_friends.friends.isNotEmpty) ...[
                              const SizedBox(height: 10),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: [
                                  for (final f in _friends.friends)
                                    FilterChip(
                                      label: Text(
                                        f.name.isNotEmpty
                                            ? f.name
                                            : '@${f.username ?? f.id}',
                                      ),
                                      selected: _notify!
                                          .lobbyInviteExceptions.userIds
                                          .contains(f.id),
                                      onSelected: (sel) {
                                        final set = {
                                          ..._notify!
                                              .lobbyInviteExceptions.userIds,
                                        };
                                        if (sel) {
                                          set.add(f.id);
                                        } else {
                                          set.remove(f.id);
                                        }
                                        setState(() {
                                          _notify!.lobbyInviteExceptions.userIds =
                                              set.toList();
                                        });
                                      },
                                    ),
                                ],
                              ),
                            ],
                          ],
                        ],
                      ],
                    ),
                  ),
                ),
              const SizedBox(height: 14),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(tr('Cancelar')),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _loading || _saving ? null : _save,
                    child: Text(_saving ? tr('Salvando...') : tr('Salvar')),
                  ),
                ],
              ),
            ],
          ),
    );
  }
}

class _DesktopFriendsDialog extends StatefulWidget {
  const _DesktopFriendsDialog({required this.onOpenUser});

  final ValueChanged<String> onOpenUser;

  @override
  State<_DesktopFriendsDialog> createState() => _DesktopFriendsDialogState();
}

class _DesktopFriendsDialogState extends State<_DesktopFriendsDialog> {
  final TextEditingController _search = TextEditingController();
  Friends _friends = Friends(const [], const [], const []);
  List<ProfileUser> _results = const [];
  final Set<int> _busyIds = <int>{};
  int _searchSeq = 0;
  bool _loading = true;
  bool _searching = false;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_inWidgetTest) {
      setState(() => _loading = false);
      return;
    }
    try {
      final fr = await loadFriends();
      if (!mounted) return;
      setState(() {
        _friends = fr;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _onQueryChanged(String q) {
    _debounce?.cancel();
    final trimmed = q.trim();
    final seq = ++_searchSeq;
    if (trimmed.isEmpty) {
      setState(() {
        _results = const [];
        _searching = false;
      });
      return;
    }
    if (_inWidgetTest) return;
    _debounce = Timer(const Duration(milliseconds: 280), () async {
      if (!mounted || seq != _searchSeq) return;
      setState(() => _searching = true);
      try {
        final list = await searchPeople(trimmed);
        if (!mounted || seq != _searchSeq) return;
        setState(() => _results = list);
      } catch (_) {
      } finally {
        if (mounted && seq == _searchSeq) {
          setState(() => _searching = false);
        }
      }
    });
  }

  Future<void> _runFriendAction(
    ProfileUser u,
    Future<void> Function() action,
  ) async {
    if (_busyIds.contains(u.id)) return;
    setState(() => _busyIds.add(u.id));
    try {
      await action();
      invalidateProfileCache();
      profileVersion.value++;
      if (!mounted) return;
      await _load();
    } catch (e) {
      if (mounted) {
        final msg = e is ApiException && e.code != 'network'
            ? e.message
            : tr('Não deu certo — verifique a internet');
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(msg)),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busyIds.remove(u.id));
      } else {
        _busyIds.remove(u.id);
      }
    }
  }

  String _targetOf(ProfileUser u) =>
      (u.username != null && u.username!.isNotEmpty) ? u.username! : 'id:${u.id}';

  Widget _userTile(ProfileUser u, Widget action) {
    final cs = Theme.of(context).colorScheme;
    final name = u.name.isNotEmpty ? u.name : '@${u.username ?? u.id}';
    final subtitle =
        (u.username != null && u.username!.isNotEmpty) ? '@${u.username}' : '';
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: _UserAvatarCircle(url: u.avatarUrl, name: name, size: 36),
      title: Row(
        children: [
          Flexible(child: Text(name, overflow: TextOverflow.ellipsis)),
          if (u.tester) ...[const SizedBox(width: 6), const BetaBadge()],
        ],
      ),
      subtitle: subtitle.isNotEmpty
          ? Text(
              subtitle,
              style: TextStyle(
                fontSize: 12,
                color: cs.onSurfaceVariant,
              ),
            )
          : null,
      trailing: action,
      onTap: () => widget.onOpenUser(_targetOf(u)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return _buildSettingsDialog(
      context,
      maxWidth: 500,
      maxHeight: 580,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
              Row(
                children: [
                  const Icon(Icons.group_rounded, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      tr('Amigos e pedidos'),
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded, size: 20),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _search,
                onChanged: _onQueryChanged,
                decoration: InputDecoration(
                  hintText: tr('Buscar por @username ou nome...'),
                  prefixIcon: const Icon(Icons.search_rounded, size: 18),
                  isDense: true,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              if (_loading || _searching)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 28),
                  child: Center(child: PolyLiquidLoader()),
                )
              else
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      if (_search.text.trim().isNotEmpty) ...[
                        if (_results.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 20),
                            child: Center(
                              child: Text(
                                tr('Ninguém encontrado'),
                                style: TextStyle(
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ),
                          )
                        else
                          for (final u in _results)
                            _userTile(
                              u,
                              FilledButton.tonal(
                                onPressed: _busyIds.contains(u.id)
                                    ? null
                                    : () => _runFriendAction(
                                          u,
                                          () => Api.instance
                                              .addFriend(_targetOf(u)),
                                        ),
                                child: Text(tr('Adicionar')),
                              ),
                            ),
                      ] else ...[
                        if (_friends.incoming.isNotEmpty) ...[
                          Text(
                            tr('Pedidos recebidos'),
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                          for (final u in _friends.incoming)
                            _userTile(
                              u,
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  FilledButton.tonal(
                                    onPressed: _busyIds.contains(u.id)
                                        ? null
                                        : () => _runFriendAction(
                                              u,
                                              () => Api.instance
                                                  .addFriend(_targetOf(u)),
                                            ),
                                    child: Text(tr('Aceitar')),
                                  ),
                                  const SizedBox(width: 4),
                                  IconButton(
                                    tooltip: tr('Recusar'),
                                    onPressed: _busyIds.contains(u.id)
                                        ? null
                                        : () => _runFriendAction(
                                              u,
                                              () => Api.instance
                                                  .removeFriend(_targetOf(u)),
                                            ),
                                    icon: const Icon(Icons.close_rounded),
                                  ),
                                ],
                              ),
                            ),
                          const SizedBox(height: 8),
                        ],
                        if (_friends.friends.isNotEmpty) ...[
                          Text(
                            tr('Amigos'),
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                          for (final u in _friends.friends)
                            _userTile(
                              u,
                              TextButton(
                                onPressed: _busyIds.contains(u.id)
                                    ? null
                                    : () => _runFriendAction(
                                          u,
                                          () => Api.instance
                                              .removeFriend(_targetOf(u)),
                                        ),
                                child: Text(tr('Excluir')),
                              ),
                            ),
                        ] else if (_friends.incoming.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 28),
                            child: Center(
                              child: Text(
                                tr('Você ainda não tem amigos'),
                                style: TextStyle(
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
            ],
          ),
    );
  }
}

class _UserAvatarCircle extends StatelessWidget {
  const _UserAvatarCircle({
    required this.url,
    required this.name,
    required this.size,
  });

  final String? url;
  final String name;
  final double size;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final trimmed = name.trim();
    final letter = trimmed.isNotEmpty
        ? String.fromCharCode(trimmed.runes.first).toUpperCase()
        : '?';
    Widget fallback() => Container(
          width: size,
          height: size,
          color: cs.primary.withValues(alpha: 0.2),
          alignment: Alignment.center,
          child: Text(
            letter,
            style: TextStyle(
              fontWeight: FontWeight.w700,
              color: cs.primary,
            ),
          ),
        );

    return ClipOval(
      child: (url != null && url!.isNotEmpty && !_inWidgetTest)
          ? Image(
              image: artProvider(url!, size: size),
              width: size,
              height: size,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => fallback(),
            )
          : fallback(),
    );
  }
}

class _SettingsSearchItem {
  const _SettingsSearchItem({
    required this.title,
    required this.subtitle,
    required this.tab,
    required this.tabLabel,
    required this.icon,
    required this.keywords,
    this.subView,
    this.openImportDialog = false,
  });

  final String title;
  final String subtitle;
  final int tab;
  final String tabLabel;
  final PolyIconKind icon;
  final String keywords;
  final _InterfaceSubView? subView;
  final bool openImportDialog;
}

class _SettingsSearchResultRow extends StatefulWidget {
  const _SettingsSearchResultRow({
    required this.item,
    required this.isDark,
    required this.ink,
    required this.ink2,
    required this.titleWidget,
    required this.subtitleWidget,
    required this.onTap,
  });

  final _SettingsSearchItem item;
  final bool isDark;
  final Color ink;
  final Color ink2;
  final Widget titleWidget;
  final Widget subtitleWidget;
  final VoidCallback onTap;

  @override
  State<_SettingsSearchResultRow> createState() =>
      _SettingsSearchResultRowState();
}

class _SettingsSearchResultRowState extends State<_SettingsSearchResultRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final ink = widget.ink;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 13),
          decoration: BoxDecoration(
            color: _hovered
                ? ink.withValues(alpha: widget.isDark ? 0.05 : 0.04)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 24,
                child: Center(
                  child: PolyMinimalIcon(
                    widget.item.icon,
                    size: 17,
                    color: widget.ink2,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    widget.titleWidget,
                    const SizedBox(height: 2),
                    widget.subtitleWidget,
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: ink.withValues(alpha: widget.isDark ? 0.06 : 0.045),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: ink.withValues(alpha: 0.11),
                    width: 1,
                  ),
                ),
                child: Text(
                  '${widget.item.tabLabel} →',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: widget.ink2,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DesktopAutoDownloadSettingsRows extends StatefulWidget {
  const _DesktopAutoDownloadSettingsRows({required this.ink2});

  final Color ink2;

  @override
  State<_DesktopAutoDownloadSettingsRows> createState() =>
      _DesktopAutoDownloadSettingsRowsState();
}

class _DesktopAutoDownloadSettingsRowsState
    extends State<_DesktopAutoDownloadSettingsRows> {
  List<PlaylistInfo> _playlists = const [];

  @override
  void initState() {
    super.initState();
    playlistsVersion.addListener(_reloadPlaylists);
    _reloadPlaylists();
  }

  @override
  void dispose() {
    playlistsVersion.removeListener(_reloadPlaylists);
    super.dispose();
  }

  Future<void> _reloadPlaylists() async {
    try {
      final list = await playlists();
      if (mounted) setState(() => _playlists = list);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final mgr = OfflineManager.instance;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final ink = isDark ? const Color(0xFFF6F6F8) : const Color(0xFF111214);

    return ListenableBuilder(
      listenable: Listenable.merge([
        mgr.autoOfflineFavs,
        mgr.autoOfflinePlaylists,
        mgr.autoOfflinePlaylistIds,
        mgr.autoOfflineWifiOnly,
      ]),
      builder: (context, _) {
        final favOn = mgr.autoOfflineFavs.value;
        final plAnyOn = mgr.hasAnyPlaylistAutoDownload;
        final plSubtitle = formatAutoDownloadPlaylistsSubtitle(_playlists);
        final plBadge = formatAutoDownloadPlaylistsBadge(_playlists);

        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _SettingsRow(
              icon: Icons.favorite_border_rounded,
              minimalIcon: PolyIconKind.download,
              iconColor: widget.ink2,
              title: tr('Download automático das curtidas'),
              subtitle: tr('Baixar faixas ao adicionar às Curtidas'),
              trailing: PolySettingsSwitch(
                key: const ValueKey('desktop_settings_auto_fav_switch'),
                value: favOn,
                onChanged: (v) {
                  tick();
                  unawaited(mgr.setAutoOfflineFavs(v));
                },
              ),
            ),
            _SettingsRow(
              icon: Icons.playlist_add_check_rounded,
              minimalIcon: PolyIconKind.download,
              iconColor: widget.ink2,
              title: tr('Download automático de playlists'),
              subtitle: plSubtitle,
              trailing: PolySettingsSwitch(
                key: const ValueKey('desktop_settings_auto_pl_switch'),
                value: plAnyOn,
                onChanged: (v) {
                  tick();
                  unawaited(mgr.setAutoOfflinePlaylists(v));
                },
              ),
            ),
            _SettingsRow(
              key: const ValueKey('desktop_settings_auto_pl_pick'),
              icon: Icons.checklist_rounded,
              minimalIcon: PolyIconKind.library,
              iconColor: widget.ink2,
              title: tr('Escolher playlists'),
              subtitle: tr('Configurar o download automático de playlists específicas'),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (plBadge.isNotEmpty) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: ink.withValues(alpha: 0.20),
                          width: 1,
                        ),
                        color: ink.withValues(alpha: isDark ? 0.06 : 0.05),
                      ),
                      child: Text(
                        plBadge,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: ink,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: widget.ink2,
                  ),
                ],
              ),
              onTap: () {
                tick();
                unawaited(showAutoDownloadPlaylistsPicker(context));
              },
            ),
          ],
        );
      },
    );
  }
}
