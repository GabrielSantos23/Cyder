// Updates from GitHub Releases: finds the newest one, and when the person asks downloads
// its cyder.exe, checks the SHA-256, puts it in place of the launcher and restarts.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';

import 'win_platform_service.dart';

const _latest = 'https://api.github.com/repos/GabrielSantos23/Waveform/releases/latest';
const updatePage = 'https://github.com/GabrielSantos23/Waveform/releases/latest';

enum UpdateCheck { upToDate, available, failed }

/// [manual]: this copy can't replace itself (Program Files), the person downloads the installer.
enum UpdatePhase { available, downloading, failed, manual }

class UpdateStatus {
  const UpdateStatus(this.version, this.url, this.digest, {this.phase = UpdatePhase.available, this.percent = 0});

  final String version, url, digest;
  final UpdatePhase phase;
  final int percent;

  UpdateStatus at(UpdatePhase phase, [int percent = 0]) =>
      UpdateStatus(version, url, digest, phase: phase, percent: percent);
}

/// What the update toast shows; null hides it.
final updateStatus = ValueNotifier<UpdateStatus?>(null);
String? _dismissed;

void dismissUpdate() {
  _dismissed = updateStatus.value?.version;
  updateStatus.value = null;
}

/// "v0.15.10" is newer than "0.15.9".
bool isNewerVersion(String tag, String current) {
  List<int> parts(String v) =>
      v.replaceFirst('v', '').split(RegExp(r'[.\-+]')).take(3).map((p) => int.tryParse(p) ?? 0).toList();
  final a = parts(tag), b = parts(current);
  for (var i = 0; i < 3; i++) {
    final x = i < a.length ? a[i] : 0, y = i < b.length ? b[i] : 0;
    if (x != y) return x > y;
  }
  return false;
}

/// Renames [exe] aside and puts [bytes] in its place; on failure the old one goes back.
/// The launcher deletes the `.poly-old` and `.poly-new` files on its next start.
Future<void> swapLauncher(File exe, List<int> bytes) async {
  final next = File('${exe.path}.poly-new');
  final old = File('${exe.path}.poly-old');
  await next.writeAsBytes(bytes, flush: true);
  if (await old.exists()) await old.delete();
  await exe.rename(old.path);
  try {
    await next.rename(exe.path);
  } catch (_) {
    await old.rename(exe.path);
    rethrow;
  }
}

/// Looks for a newer release and shows it in the toast. One the person closed stays closed
/// until the next start, unless they ask ([manual]).
Future<UpdateCheck> checkForUpdate({bool manual = false}) async {
  // Set by the single-exe launcher; a development build has none and never updates itself.
  if (Platform.environment['POLY_LAUNCHER_EXE'] == null) return UpdateCheck.upToDate;
  if (updateStatus.value != null) return UpdateCheck.available;
  try {
    final res = await http
        .get(Uri.parse(_latest), headers: const {'Accept': 'application/vnd.github+json', 'User-Agent': 'Waveform'})
        .timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) return UpdateCheck.failed;
    final release = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    final tag = release['tag_name'] as String;
    if (!isNewerVersion(tag, (await PackageInfo.fromPlatform()).version)) return UpdateCheck.upToDate;
    final asset = (release['assets'] as List).cast<Map<String, dynamic>>().firstWhere((a) => a['name'] == 'cyder.exe');
    final version = tag.replaceFirst('v', '');
    if (manual || version != _dismissed) {
      updateStatus.value ??=
          UpdateStatus(version, asset['browser_download_url'] as String, asset['digest'] as String);
    }
    return UpdateCheck.available;
  } catch (_) {
    return UpdateCheck.failed;
  }
}

/// Downloads and installs the release in the toast, then restarts the app.
Future<void> installUpdate() async {
  final update = updateStatus.value;
  if (update == null || update.phase == UpdatePhase.downloading) return;
  updateStatus.value = update.at(UpdatePhase.downloading);
  final client = http.Client();
  try {
    final launcher = File(Platform.environment['POLY_LAUNCHER_EXE']!);
    final res = await client.send(http.Request('GET', Uri.parse(update.url))).timeout(const Duration(seconds: 30));
    if (res.statusCode != 200) throw HttpException('${res.statusCode}');
    final total = res.contentLength ?? 0;
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in res.stream.timeout(const Duration(seconds: 30))) {
      bytes.add(chunk);
      final percent = total > 0 ? bytes.length * 100 ~/ total : 0;
      if (percent != updateStatus.value?.percent) updateStatus.value = update.at(UpdatePhase.downloading, percent);
    }
    final exe = bytes.takeBytes();
    if ('sha256:${sha256.convert(exe)}' != update.digest) throw const FormatException('sha256');
    try {
      await swapLauncher(launcher, exe);
    } on FileSystemException {
      updateStatus.value = update.at(UpdatePhase.manual);
      return;
    }
    // The launcher waits for this process to end before it opens the new version.
    await Process.start(launcher.path, const [],
        environment: {'POLY_WAIT_PID': '$pid'}, mode: ProcessStartMode.detached);
    await WinPlatformService.instance.quitApp();
  } catch (_) {
    updateStatus.value = update.at(UpdatePhase.failed);
  } finally {
    client.close();
  }
}
