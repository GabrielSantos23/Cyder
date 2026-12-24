// Updates from GitHub Releases: downloads the new cyder.exe, checks its SHA-256 and
// puts it in place of the launcher. The next start runs it.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';

const _latest = 'https://api.github.com/repos/GabrielSantos23/Cyder/releases/latest';

enum UpdateResult { upToDate, installed, failed }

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

String? _installedVersion;
Future<UpdateResult>? _running;

/// Checks once at a time; a second call gets the one already running.
Future<UpdateResult> checkForUpdate() =>
    _running ??= _check().catchError((_) => UpdateResult.failed).whenComplete(() => _running = null);

// shortcut: an all-users install (Program Files) can't be replaced without admin rights and reports
// `failed`; run cyder-setup elevated when someone needs it.
Future<UpdateResult> _check() async {
  // Set by the single-exe launcher; a development build has none and never updates itself.
  final launcher = Platform.environment['POLY_LAUNCHER_EXE'];
  if (launcher == null) return UpdateResult.upToDate;
  final res = await http
      .get(Uri.parse(_latest), headers: const {'Accept': 'application/vnd.github+json', 'User-Agent': 'Cyder'})
      .timeout(const Duration(seconds: 20));
  if (res.statusCode != 200) return UpdateResult.failed;
  final release = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
  final tag = release['tag_name'] as String;
  if (tag == _installedVersion) return UpdateResult.installed;
  if (!isNewerVersion(tag, (await PackageInfo.fromPlatform()).version)) return UpdateResult.upToDate;
  final asset = (release['assets'] as List).cast<Map<String, dynamic>>().firstWhere((a) => a['name'] == 'cyder.exe');
  final digest = asset['digest'] as String;
  final exe = await http.get(Uri.parse(asset['browser_download_url'] as String)).timeout(const Duration(minutes: 15));
  if (exe.statusCode != 200 || 'sha256:${sha256.convert(exe.bodyBytes)}' != digest) return UpdateResult.failed;
  await swapLauncher(File(launcher), exe.bodyBytes);
  _installedVersion = tag;
  return UpdateResult.installed;
}
