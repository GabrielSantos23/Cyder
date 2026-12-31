// The profile kept on this computer: name, pictures and followed artists.
import 'dart:convert' show jsonDecode;
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:path_provider/path_provider.dart' show getApplicationSupportDirectory;

import 'search_source_preset.dart' show normalizeArtistSource;
import 'spotify_mode.dart' show followOnSpotify, spotifyActive, spotifyUser;
import 'src/rust/api/library.dart' show followArtist, followed, getSetting, setSetting, unfollowArtist;

/// Bumped when something shown on the profile changed, so screens reload.
final ValueNotifier<int> profileVersion = ValueNotifier(0);

const _nameKey = 'profile_name_v1';
const _avatarKey = 'profile_avatar_v1';
String _name = '';

/// `file://` address of the picture; empty without one.
String profileAvatar = '';

/// The chosen name, else the Spotify user; empty without both.
String get ownerName => _name.isNotEmpty ? _name : (spotifyUser.value ?? '');

/// What the profile is called, never empty.
String get profileName => ownerName.isEmpty ? 'Waveform' : ownerName;

Future<void> loadLocalProfile() async {
  _name = (await getSetting(key: _nameKey) ?? await _oldAccountName()).trim();
  profileAvatar = await getSetting(key: _avatarKey) ?? '';
  profileVersion.value++;
}

/// The name of the online account earlier versions had.
Future<String> _oldAccountName() async {
  try {
    final old = jsonDecode(await getSetting(key: 'cached_own_profile_v1') ?? '{}') as Map;
    return (old['id'] as int? ?? 0) > 0 ? old['name'] as String? ?? '' : '';
  } catch (_) {
    return '';
  }
}

Future<void> saveProfileName(String name) async {
  await setSetting(key: _nameKey, value: name.trim());
  _name = name.trim();
  profileVersion.value++;
}

/// Keeps [picked] in the app's folder; null takes the picture away.
Future<void> saveProfileAvatar(File? picked) async {
  final url = picked == null ? '' : await keepProfileImage(picked, 'avatar');
  await setSetting(key: _avatarKey, value: url);
  final old = profileAvatar;
  profileAvatar = url;
  profileVersion.value++;
  await deleteProfileImage(old);
}

/// The new name on every save keeps the image cache from showing the old one.
Future<String> keepProfileImage(File picked, String kind) async {
  final dir = await getApplicationSupportDirectory();
  final copy = await picked.copy('${dir.path}/${kind}_${DateTime.now().millisecondsSinceEpoch}.jpg');
  return Uri.file(copy.path).toString();
}

Future<void> deleteProfileImage(String url) async {
  final uri = Uri.tryParse(url);
  if (uri == null || !uri.isScheme('file')) return;
  try {
    await File(uri.toFilePath()).delete();
  } on FileSystemException {
    // Already gone.
  }
}

/// Unfollowing removes the artist from every source, whatever the letter case.
Future<void> toggleArtistFollow({
  required String source,
  required String name,
  String? avatar,
  required bool follow,
}) async {
  final clean = name.trim();
  if (clean.isEmpty) return;
  if (spotifyActive.value && normalizeArtistSource(source) == 'spotify') {
    await followOnSpotify(clean, follow);
  }
  if (follow) {
    await followArtist(source: normalizeArtistSource(source), name: clean, avatar: avatar);
  } else {
    for (final a in await followed()) {
      if (a.name.trim().toLowerCase() == clean.toLowerCase()) {
        await unfollowArtist(source: a.source, name: a.name);
      }
    }
  }
  profileVersion.value++;
}
