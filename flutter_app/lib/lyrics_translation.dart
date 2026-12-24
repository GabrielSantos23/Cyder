// Translates lyrics with MyMemory (mymemory.translated.net), a free public API with a
// daily limit. What came back is kept on disk, so a song spends the limit only once.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha1;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'src/rust/api/library.dart' show getSetting, setSetting;

const Map<String, String> translationLanguages = {
  'pt': 'Português',
  'en': 'English',
  'es': 'Español',
  'fr': 'Français',
  'de': 'Deutsch',
  'it': 'Italiano',
  'ja': '日本語',
  'ko': '한국어',
  'ru': 'Русский',
};

const _onKey = 'lyrics_translation_on';
const _langKey = 'lyrics_translation_lang';
const _emailKey = 'lyrics_translation_email';

final ValueNotifier<bool> translateLyricsOn = ValueNotifier(false);
final ValueNotifier<String> translateLyricsTo = ValueNotifier(_systemLanguage());

/// Raises MyMemory's daily limit. Empty until the user types one.
final ValueNotifier<String> translationEmail = ValueNotifier('');

String _systemLanguage() {
  final code = PlatformDispatcher.instance.locale.languageCode;
  return translationLanguages.containsKey(code) ? code : 'en';
}

Future<void> loadLyricsTranslation() async {
  translateLyricsOn.value = await getSetting(key: _onKey) == '1';
  final lang = await getSetting(key: _langKey);
  if (translationLanguages.containsKey(lang)) translateLyricsTo.value = lang!;
  translationEmail.value = await getSetting(key: _emailKey) ?? '';
}

Future<void> setTranslateLyricsOn(bool on) {
  translateLyricsOn.value = on;
  return setSetting(key: _onKey, value: on ? '1' : '0');
}

Future<void> setTranslateLyricsTo(String lang) {
  translateLyricsTo.value = lang;
  return setSetting(key: _langKey, value: lang);
}

Future<void> setTranslationEmail(String email) {
  translationEmail.value = email;
  return setSetting(key: _emailKey, value: email);
}

/// The day's free translations are used up.
class TranslationLimitReached implements Exception {}

/// The translation of each line that has one, by its text; empty when the lyrics are
/// already in the language asked for.
typedef LineTranslations = Map<String, String>;

@visibleForTesting
http.Client? debugTranslationHttp;
@visibleForTesting
Directory? debugTranslationDir;

final http.Client _shared = http.Client();
final Map<String, Future<LineTranslations>> _running = {};
final RegExp _letter = RegExp(r'\p{L}', unicode: true);

/// MyMemory takes 500 bytes at a time.
const int _maxBytes = 500;

/// Groups of lines, each small enough for one request. Repeated lines go once.
@visibleForTesting
List<List<String>> translationChunks(Iterable<String> lines) {
  final out = <List<String>>[];
  var room = 0;
  for (final line in {for (final l in lines) l.trim()}) {
    final size = utf8.encode(line).length + 1;
    if (!line.contains(_letter) || size > _maxBytes) continue;
    if (size > room) {
      out.add([]);
      room = _maxBytes;
    }
    out.last.add(line);
    room -= size;
  }
  return out;
}

Future<LineTranslations> translateLyricLines(List<String> lines, String to) {
  final key = '$to\n${lines.join('\n')}';
  // Braces: whenComplete would wait for the future that remove() returns, itself.
  return _running[key] ??= _translate(lines, to).whenComplete(() {
    _running.remove(key);
  });
}

Future<LineTranslations> _translate(List<String> lines, String to) async {
  final out = <String, String>{};
  for (final chunk in translationChunks(lines)) {
    final (from, translated) = await _translateChunk(chunk, to);
    if (from == to) return const {};
    // shortcut: a group that comes back with other line breaks stays untranslated,
    // ask line by line if that turns out to be common.
    if (translated.length != chunk.length) continue;
    for (final (i, line) in chunk.indexed) {
      final text = translated[i].trim();
      if (text.isNotEmpty && text.toLowerCase() != line.toLowerCase()) out[line] = text;
    }
  }
  return out;
}

/// The language found and the lines translated.
Future<(String, List<String>)> _translateChunk(List<String> lines, String to) async {
  final text = lines.join('\n');
  // shortcut: never emptied, about 2 KB a song, trim it if it ever grows too large.
  final dir = debugTranslationDir ??
      Directory('${(await getApplicationSupportDirectory()).path}/lyrics_translations');
  final file = File('${dir.path}/$to-${sha1.convert(utf8.encode(text))}.json');
  if (await file.exists()) {
    try {
      final saved = jsonDecode(await file.readAsString()) as Map;
      return (saved['from'] as String, (saved['lines'] as List).cast<String>());
    } catch (e) {
      debugPrint('saved translation: $e'); // Damaged: asked for again.
    }
  }

  final reply = await (debugTranslationHttp ?? _shared)
      .get(Uri.https('api.mymemory.translated.net', '/get', {
        'q': text,
        'langpair': 'Autodetect|${to == 'pt' ? 'pt-BR' : to}',
        if (translationEmail.value.isNotEmpty) 'de': translationEmail.value,
      }))
      .timeout(const Duration(seconds: 15));
  if (reply.statusCode == 429) throw TranslationLimitReached();
  final json = jsonDecode(utf8.decode(reply.bodyBytes)) as Map;
  final status = '${json['responseStatus']}';
  final data = json['responseData'];
  final translated = data is Map ? data['translatedText'] : null;
  if (status == '429' ||
      json['quotaFinished'] == true ||
      (translated is String && translated.startsWith('MYMEMORY WARNING'))) {
    throw TranslationLimitReached();
  }
  if (status != '200' || translated is! String) {
    throw HttpException('MyMemory: $status ${json['responseDetails']}');
  }
  final from = '${(data as Map)['detectedLanguage'] ?? ''}'.split('-').first;
  final out = translated.split('\n');
  await dir.create(recursive: true);
  await file.writeAsString(jsonEncode({'from': from, 'lines': out}));
  return (from, out);
}
