import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:video_player_win/video_player_win.dart';

import '../ambient_pulse.dart' show AmbientPulse;
import '../anim_settings.dart'
    show AnimationQuality, animPausePolicy, animQuality, motionCovers;
import '../apple_artist_art.dart' show appleAlbumMotion, startMotionAtZero;
import '../artist_names.dart' show artistsOf;
import '../src/rust/api/core.dart' show Track;
import 'win_platform_service.dart';

/// A picture ([child]), and over it Apple Music's moving version of it when there
/// is one. The still picture stays whenever the video is missing or fails.
class MotionCover extends StatefulWidget {
  const MotionCover({
    super.key,
    required this.find,
    this.playing = true,
    this.alignment = Alignment.center,
    required this.child,
  });

  /// The cover of the song [track]; it moves while the song plays.
  MotionCover.song(Track track, {required this.playing, required this.child})
    : find = (() => appleAlbumMotion(
        track.title,
        artistsOf(track).firstOrNull ?? '',
        song: true,
      )),
      alignment = Alignment.center,
      super(key: ValueKey('${track.source}:${track.id}'));

  /// Asked once, for the address of the MP4. Another picture needs another [key].
  final Future<Uri?> Function() find;
  final bool playing;

  /// Part of the video that stays when it has another shape than the picture.
  final Alignment alignment;
  final Widget child;

  @override
  State<MotionCover> createState() => _MotionCoverState();
}

class _MotionCoverState extends State<MotionCover> {
  final _win = WinPlatformService.instance;
  late final _motion = Listenable.merge([
    motionCovers,
    animQuality,
    animPausePolicy,
    _win.hiddenToTray,
    _win.windowMinimized,
    _win.windowFocused,
  ]);
  WinVideoPlayerController? _video;
  bool _asked = false;

  @override
  void initState() {
    super.initState();
    _motion.addListener(_sync);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(MotionCover old) {
    super.didUpdateWidget(old);
    _sync();
  }

  @override
  void dispose() {
    _motion.removeListener(_sync);
    unawaited(_video?.dispose());
    super.dispose();
  }

  bool get _allowed =>
      motionCovers.value &&
      animQuality.value == AnimationQuality.smooth &&
      !MediaQuery.disableAnimationsOf(context);

  void _sync() {
    if (!Platform.isWindows || AmbientPulse.isWidgetTest) return;
    if (_allowed && !_asked) {
      _asked = true;
      unawaited(_load());
    }
    final video = _video;
    if (video == null) return;
    final run = _allowed && widget.playing && _win.shouldRunAmbientMotion;
    unawaited((run ? video.play() : video.pause()).catchError((Object _) {}));
    setState(() {}); // shown or not, by [_allowed]
  }

  Future<void> _load() async {
    try {
      final uri = await widget.find();
      if (uri == null || !mounted || !await _win.canPlayVideo()) return;
      final file = await _download(uri);
      if (!mounted) return;
      final video = WinVideoPlayerController.file(file);
      await video.initialize();
      if (!mounted || !video.value.isInitialized) {
        await video.dispose();
        return;
      }
      await video.setLooping(true);
      await video.setVolume(0);
      if (!mounted) {
        await video.dispose();
        return;
      }
      _video = video;
      _sync();
    } catch (e) {
      debugPrint('motion cover: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final video = _video;
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        if (video != null && _allowed)
          TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: 1),
            duration: const Duration(milliseconds: 250),
            builder: (_, opacity, child) => Opacity(opacity: opacity, child: child),
            child: ExcludeSemantics(
              child: RepaintBoundary(
                child: FittedBox(
                  fit: BoxFit.cover,
                  alignment: widget.alignment,
                  clipBehavior: Clip.hardEdge,
                  child: SizedBox.fromSize(
                    size: video.value.size,
                    child: WinVideoPlayer(video),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

final Map<Uri, Future<File>> _downloads = {};

/// Kept on disk, so a song played again doesn't download it again. The player bar
/// and the page behind it can ask for the same one at once.
Future<File> _download(Uri uri) => _downloads[uri] ??= _fetch(uri).whenComplete(() {
      // A body, not `=>`: whenComplete would wait for the future that remove returns.
      _downloads.remove(uri);
    });

Future<File> _fetch(Uri uri) async {
  final dir = Directory('${(await getTemporaryDirectory()).path}\\cyder_motion');
  final file = File('${dir.path}\\${uri.pathSegments.last}');
  if (await file.exists()) return file;
  await dir.create(recursive: true);
  final kept = [
    await for (final f in dir.list())
      if (f is File) (f, (await f.stat()).modified),
  ]..sort((a, b) => b.$2.compareTo(a.$2));
  for (final (old, _) in kept.skip(19)) {
    // One that is playing can't be deleted; it goes next time.
    await old.delete().then<void>((_) {}, onError: (_) {});
  }
  final r = await http.get(uri).timeout(const Duration(seconds: 60));
  if (r.statusCode != 200) throw http.ClientException('HTTP ${r.statusCode}', uri);
  startMotionAtZero(r.bodyBytes);
  // Renamed when complete, so a cut download is never taken for the video.
  final part = File('${file.path}.part');
  await part.writeAsBytes(r.bodyBytes);
  return part.rename(file.path);
}
