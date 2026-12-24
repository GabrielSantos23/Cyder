// Where the music plays: the outputs of this computer and the account's Spotify devices.
import 'dart:async' show unawaited;

import 'package:flutter/material.dart';

import '../i18n.dart' show tr;
import '../settings_page.dart' show tick;
import '../spotify_mode.dart' show listeningElsewhere, spotifyPlayback;
import '../src/rust/api/library.dart' show getSetting, setSetting;
import '../src/rust/api/spotify.dart' show SpotifyDevice, spotifyTransfer;
import '../src/rust/api/win_audio.dart';
import 'desktop_theme_tokens.dart' show DesktopTokens;
import 'soloist.dart' show SoloistService;

const _outputKey = 'win_audio_device';

/// The chosen output; null follows the system.
final ValueNotifier<String?> audioOutput = ValueNotifier<String?>(null);

/// Goes back to the saved output, unless it is unplugged now.
Future<void> initAudioOutput() async {
  final name = await getSetting(key: _outputKey);
  if (name == null || name.isEmpty) return;
  final id = await winAudioDeviceId(name: name);
  if (id == null) return;
  audioOutput.value = name;
  SoloistService.instance.audioDevice = id;
  // Opening an output can take a while; the first frame does not wait for it.
  unawaited(winAudioSetDevice(name: name).catchError((Object e) {
    debugPrint('audio output: $e');
    audioOutput.value = null;
  }));
}

/// Moves the app's sound to [name], or to the system's default when null.
Future<void> setAudioOutput(String? name) async {
  await winAudioSetDevice(name: name);
  await setSetting(key: _outputKey, value: name ?? '');
  audioOutput.value = name;
  await SoloistService.instance
      .setAudioDevice(name == null ? null : await winAudioDeviceId(name: name));
}

/// Header button that shows where the account is listening and opens the device menu.
class AudioDevicesButton extends StatefulWidget {
  const AudioDevicesButton({super.key, this.listOutputs = winAudioListDevices});

  final Future<List<String>> Function() listOutputs;

  @override
  State<AudioDevicesButton> createState() => _AudioDevicesButtonState();
}

class _AudioDevicesButtonState extends State<AudioDevicesButton> {
  bool _open = false;

  SpotifyDevice? get _elsewhere =>
      listeningElsewhere(spotifyPlayback.value, here: SoloistService.instance.active);

  Future<void> _showMenu() async {
    if (_open) return;
    tick();
    setState(() => _open = true);
    var outputs = const <String>[];
    try {
      outputs = await widget.listOutputs();
    } catch (e) {
      debugPrint('audio outputs: $e');
    }
    if (!mounted) return;
    final box = context.findRenderObject()! as RenderBox;
    final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
    final corner = box.localToGlobal(box.size.bottomRight(const Offset(0, 8)), ancestor: overlay);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final action = await showMenu<Future<void> Function()>(
      context: context,
      position: RelativeRect.fromLTRB(
        corner.dx,
        corner.dy,
        overlay.size.width - corner.dx,
        0,
      ),
      constraints: const BoxConstraints(minWidth: 260, maxWidth: 340),
      color: DesktopTokens.menuSurface(context),
      surfaceTintColor: Colors.transparent,
      elevation: 12,
      shadowColor: Colors.black.withValues(alpha: 0.60),
      shape: DesktopTokens.menuShape(context),
      items: _items(outputs),
    );
    if (mounted) setState(() => _open = false);
    if (action == null) return;
    try {
      await action();
    } catch (e) {
      debugPrint('audio device: $e');
      messenger?.showSnackBar(
        SnackBar(content: Text(tr('Não foi possível trocar de dispositivo'))),
      );
    }
  }

  List<PopupMenuEntry<Future<void> Function()>> _items(List<String> outputs) {
    final cs = Theme.of(context).colorScheme;
    final playback = spotifyPlayback.value;
    final elsewhere = _elsewhere;

    PopupMenuItem<Future<void> Function()> heading(String text, [String? detail]) => PopupMenuItem(
          enabled: false,
          height: detail == null ? 32 : 52,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: detail == null ? cs.onSurfaceVariant : cs.primary,
                ),
              ),
              if (detail != null)
                Text(
                  detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, color: cs.onSurface),
                ),
            ],
          ),
        );

    PopupMenuItem<Future<void> Function()> device(
      IconData icon,
      String name,
      bool selected,
      Future<void> Function() action,
    ) =>
        PopupMenuItem(
          value: action,
          height: 42,
          child: Semantics(
            selected: selected,
            child: Row(
              children: [
                Icon(icon, size: 18, color: selected ? cs.primary : cs.onSurfaceVariant),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: selected ? cs.primary : cs.onSurface,
                    ),
                  ),
                ),
                if (selected) ...[
                  const SizedBox(width: 10),
                  Icon(Icons.check_rounded, size: 17, color: cs.primary),
                ],
              ],
            ),
          ),
        );

    return [
      if (elsewhere != null) ...[
        heading(
          '${tr('Ouvindo em')} ${elsewhere.name}',
          [playback!.title, playback.artist].where((s) => s.isNotEmpty).join(' • '),
        ),
        const PopupMenuDivider(),
      ],
      heading(tr('Saída deste computador')),
      device(Icons.speaker_group_rounded, tr('Padrão do sistema'), audioOutput.value == null,
          () => setAudioOutput(null)),
      for (final name in outputs)
        device(Icons.speaker_rounded, name, audioOutput.value == name, () => setAudioOutput(name)),
      if (playback != null && playback.devices.isNotEmpty) ...[
        const PopupMenuDivider(),
        heading(tr('Dispositivos do Spotify')),
        for (final d in playback.devices)
          device(_iconOf(d.kind), d.name, d.active, () async {
            if (!d.active) await spotifyTransfer(deviceId: d.id);
          }),
      ],
    ];
  }

  static IconData _iconOf(String kind) => switch (kind) {
        'computer' => Icons.computer_rounded,
        'phone' => Icons.smartphone_rounded,
        'tv' => Icons.tv_rounded,
        _ => Icons.speaker_rounded,
      };

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: Listenable.merge([spotifyPlayback, SoloistService.instance]),
      builder: (context, _) {
        final elsewhere = _elsewhere;
        final color = elsewhere == null ? cs.onSurface.withValues(alpha: 0.92) : cs.primary;
        final label = elsewhere == null ? null : '${tr('Ouvindo em')} ${elsewhere.name}';
        return Tooltip(
          message: label ?? tr('Dispositivos de áudio'),
          child: Semantics(
            button: true,
            expanded: _open,
            child: Material(
              color: _open ? cs.onSurface.withValues(alpha: 0.18) : Colors.transparent,
              shape: const StadiumBorder(),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: _showMenu,
                hoverColor: cs.onSurface.withValues(alpha: 0.10),
                child: SizedBox(
                  height: 34,
                  child: Padding(
                    padding: EdgeInsets.only(left: 8.5, right: label == null ? 8.5 : 12),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.devices_rounded, size: 17, color: color),
                        if (label != null) ...[
                          const SizedBox(width: 7),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 170),
                            child: Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: color,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
