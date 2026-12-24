// Lyrics timed by word or syllable: TTML (Apple Music), QRC (QQ Music), YRC (NetEase)
// and LRC with a time on each word.
import 'src/rust/api/library.dart' show LyricLine;

/// A word or syllable; [text] keeps the space that follows it, if any.
class LyricWord {
  const LyricWord(this.start, this.end, this.text);

  final double start;
  final double end;
  final String text;
}

class WordLine extends LyricLine {
  const WordLine({
    required super.timeSec,
    required super.text,
    this.words = const [],
    this.adlib = const [],
    this.right = false,
  });

  /// Empty when the source only times the line.
  final List<LyricWord> words;

  /// Backing vocals sung with the line.
  final List<LyricWord> adlib;

  /// Sung by someone other than the main voice.
  final bool right;

  /// When the last word of the line ends.
  double get endSec =>
      [...words, ...adlib].fold(timeSec, (m, w) => w.end > m ? w.end : m);

  WordLine scaled(double ratio) {
    List<LyricWord> all(List<LyricWord> l) =>
        [for (final w in l) LyricWord(w.start * ratio, w.end * ratio, w.text)];
    return WordLine(
      timeSec: timeSec * ratio,
      text: text,
      words: all(words),
      adlib: all(adlib),
      right: right,
    );
  }
}

bool hasWordTiming(List<LyricLine> lines) =>
    lines.any((l) => l is WordLine && l.words.isNotEmpty);

Map<String, dynamic> lyricLineToJson(LyricLine l) {
  List<Object> all(List<LyricWord> w) => [for (final x in w) [x.start, x.end, x.text]];
  return {
    'time_sec': l.timeSec,
    'text': l.text,
    if (l is WordLine) ...{
      'words': all(l.words),
      'adlib': all(l.adlib),
      'right': l.right,
    },
  };
}

LyricLine lyricLineFromJson(Map<dynamic, dynamic> j) {
  final time = (j['time_sec'] as num?)?.toDouble() ?? 0.0;
  final text = (j['text'] as String?) ?? '';
  if (j['words'] is! List) return LyricLine(timeSec: time, text: text);
  List<LyricWord> all(Object? l) => [
        for (final w in l as List? ?? const [])
          if (w case [final num start, final num end, final String text])
            LyricWord(start.toDouble(), end.toDouble(), text),
      ];
  return WordLine(
    timeSec: time,
    text: text,
    words: all(j['words']),
    adlib: all(j['adlib']),
    right: j['right'] == true,
  );
}

final RegExp _paragraph = RegExp(r'<p(\s[^>]*)?>(.*?)</p>', dotAll: true);
final RegExp _token = RegExp(r'<[^>]*>|[^<]+');
final RegExp _spaces = RegExp(r'\s+');

/// `12.3`, `1:02.5`, `00:01:02.500`, `12.3s`, `1250ms`.
double? _time(String? raw) {
  if (raw == null) return null;
  if (raw.trim().endsWith('ms')) {
    final ms = double.tryParse(raw.trim().replaceFirst('ms', ''));
    return ms == null ? null : ms / 1000;
  }
  var sec = 0.0;
  for (final part in raw.trim().replaceFirst(RegExp(r's$'), '').split(':')) {
    final v = double.tryParse(part);
    if (v == null) return null;
    sec = sec * 60 + v;
  }
  return sec;
}

String? _attr(String tag, String name) =>
    RegExp('[\\s:]$name="([^"]*)"').firstMatch(tag)?.group(1);

String _unescape(String s) => s
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll(RegExp('&(apos|#39|#x27);'), "'")
    .replaceAll('&amp;', '&');

String _join(List<LyricWord> words) => words.map((w) => w.text).join().trim();

/// Each `<p>` is a line, each timed `<span>` a word, `x-bg` the backing vocals and
/// `agent` who sings. Untimed files give no lines; see [ttmlPlain].
List<WordLine> parseTtml(String raw) {
  void endWord(List<LyricWord> words) {
    if (words.isEmpty || words.last.text.endsWith(' ')) return;
    final w = words.removeLast();
    words.add(LyricWord(w.start, w.end, '${w.text} '));
  }

  final found = <(WordLine, String?)>[];
  for (final p in _paragraph.allMatches(raw)) {
    final tag = p.group(1) ?? '';
    var lead = <LyricWord>[];
    var adlib = <LyricWord>[];
    final bare = StringBuffer();
    // Role of each open span ('' main voice, 'bg', or 'skip' for translations) and its times.
    final open = <(String, double?, double?)>[];
    for (final m in _token.allMatches(p.group(2)!)) {
      final t = m.group(0)!;
      if (t.startsWith('</span')) {
        if (open.isNotEmpty) open.removeLast();
        continue;
      }
      if (t.startsWith('<')) {
        if (!t.startsWith('<span') || t.endsWith('/>')) continue;
        final role = _attr(t, 'role');
        final voice = role == 'x-bg'
            ? 'bg'
            : role != null && role.startsWith('x-')
                ? 'skip'
                : (open.isEmpty ? '' : open.last.$1);
        // Each group of backing vocals starts a new word.
        if (role == 'x-bg') endWord(adlib);
        open.add((voice, _time(_attr(t, 'begin')), _time(_attr(t, 'end'))));
        continue;
      }
      final (voice, start, end) = open.isEmpty ? ('', null, null) : open.last;
      if (voice == 'skip') continue;
      final words = voice == 'bg' ? adlib : lead;
      final text = _unescape(t).replaceAll(_spaces, ' ');
      if (text.trim().isEmpty) {
        // A space between spans ends the word; syllables come without one.
        endWord(words);
      } else if (start != null && end != null) {
        if (text.startsWith(' ')) endWord(words);
        words.add(LyricWord(start, end, text.trimLeft()));
      } else if (open.isEmpty) {
        bare.write(text);
      }
    }
    // Apple writes the backing vocals in brackets; here their size tells them apart.
    adlib = [
      for (final w in adlib) LyricWord(w.start, w.end, w.text.replaceAll(RegExp('[()]'), '')),
    ].where((w) => w.text.trim().isNotEmpty).toList();
    final plain = bare.toString().trim();
    if (lead.isEmpty && plain.isEmpty) (lead, adlib) = (adlib, []);
    final begin = _time(_attr(tag, 'begin')) ?? (lead.isEmpty ? null : lead.first.start);
    final text = lead.isEmpty ? plain : _join(lead);
    if (begin == null || text.isEmpty) continue;
    found.add((
      WordLine(timeSec: begin, text: text, words: lead, adlib: adlib),
      _attr(tag, 'agent'),
    ));
  }
  // The main voice is the one that sings the most; the first one wins a tie.
  final sung = <String, int>{};
  for (final (l, agent) in found) {
    if (agent != null) sung[agent] = (sung[agent] ?? 0) + l.text.length;
  }
  final main = sung.isEmpty
      ? null
      : sung.entries.reduce((a, b) => b.value > a.value ? b : a).key;
  return [
    for (final (l, agent) in found)
      WordLine(
        timeSec: l.timeSec,
        text: l.text,
        words: l.words,
        adlib: l.adlib,
        right: agent != null && agent != main,
      ),
  ]..sort((a, b) => a.timeSec.compareTo(b.timeSec));
}

/// The text of a TTML without times.
String ttmlPlain(String raw) => [
      for (final p in _paragraph.allMatches(raw))
        _unescape(p.group(2)!.replaceAll(RegExp('<[^>]*>'), ''))
            .replaceAll(_spaces, ' ')
            .trim(),
    ].where((l) => l.isNotEmpty).join('\n');

// ───────────────────────── QRC, YRC and LRC with word times

final RegExp _msHeader = RegExp(r'^\[(\d{1,8}),(\d{1,8})\](.*)$');
final RegExp _qrcWord = RegExp(r'(.*?)\((\d{1,8}),(\d{1,8})\)');
final RegExp _yrcStamp = RegExp(r'\((\d{1,8}),(\d{1,8}),-?\d+\)');
final RegExp _lrcHeader = RegExp(r'^\[(\d{1,3}:\d{2}(?:[.:]\d{1,3})?)\](.*)$');
final RegExp _lrcStamp = RegExp(r'[<\[](\d{1,3}:\d{2}(?:\.\d{1,3})?)[>\]]');
final RegExp _lrcBg = RegExp(r'\[bg:(.*)\]\s*$');

final RegExp _creditLabel = RegExp(
  r'^(written|lyrics|composed|produced|arranged|mixed|mastered)\s*by\s*[:：]'
  r'|^(lyricist|composer|producer|arranger|mixing|mastering)\s*[:：]'
  r'|^[^:：]{0,10}(词|詞|曲|编|編|制作人|製作人|监制|監製|录音|錄音|混音|母带|和声|和聲|吉他|贝斯|鼓|演唱|原唱|翻唱|策划|策劃|出品|发行|發行)[^:：]{0,6}[:：]',
  caseSensitive: false,
);

/// "作词：…", "Written by: …": who made the song, not something sung.
bool isCreditLine(String text) => _creditLabel.hasMatch(text.trim());

void _addWord(List<LyricWord> words, double start, double end, String raw) {
  final text = raw.replaceAll(_spaces, ' ');
  if (text.startsWith(' ') && words.isNotEmpty && !words.last.text.endsWith(' ')) {
    final w = words.removeLast();
    words.add(LyricWord(w.start, w.end, '${w.text} '));
  }
  if (text.trim().isNotEmpty) words.add(LyricWord(start, end < start ? start : end, text.trimLeft()));
}

double _ms(String? raw) => int.parse(raw!) / 1000;

List<WordLine> _msLines(String raw, void Function(String rest, List<LyricWord> words) read) {
  final out = <WordLine>[];
  for (final l in raw.split('\n')) {
    final m = _msHeader.firstMatch(l.trim());
    if (m == null) continue;
    final words = <LyricWord>[];
    read(m.group(3)!, words);
    final text = _join(words);
    if (text.isEmpty || isCreditLine(text)) continue;
    out.add(WordLine(timeSec: _ms(m.group(1)), text: text, words: words));
  }
  return out..sort((a, b) => a.timeSec.compareTo(b.timeSec));
}

/// QQ Music: `[start,length]word(start,length)…`, inside an XML attribute.
/// shortcut: "Singer:" labels stay in the text, upgrade if duets show them.
List<WordLine> parseQrc(String raw, {String title = '', String artist = ''}) {
  final attr = RegExp(r'LyricContent="(.*?)"\s*(?:/?>|[A-Za-z]+=)', dotAll: true).firstMatch(raw);
  final lines = _msLines(attr == null ? raw : _unescape(attr.group(1)!), (rest, words) {
    for (final m in _qrcWord.allMatches(rest)) {
      final start = _ms(m.group(2));
      _addWord(words, start, start + _ms(m.group(3)), m.group(1)!);
    }
  });
  // The first lines may be the song's name, its words all of the same length.
  String bare(String s) => s.toLowerCase().replaceAll(RegExp(r'[\s\p{P}]', unicode: true), '');
  bool isTitle(WordLine l) {
    final text = bare(l.text);
    final (t, a) = (bare(title), bare(artist));
    if (t.isNotEmpty && a.isNotEmpty && text.contains(t) && text.contains(a)) return true;
    double length(LyricWord w) => w.end - w.start;
    return l.words.length > 2 &&
        l.words.every((w) => (length(w) - length(l.words.first)).abs() < 0.01);
  }

  return [
    for (final (i, l) in lines.indexed)
      if (i >= 5 || !isTitle(l)) l,
  ];
}

/// NetEase: `[start,length](start,length,0)word…`.
List<WordLine> parseYrc(String raw) => _msLines(raw, (rest, words) {
      final stamps = _yrcStamp.allMatches(rest).toList();
      for (final (i, m) in stamps.indexed) {
        final until = i + 1 < stamps.length ? stamps[i + 1].start : rest.length;
        final start = _ms(m.group(1));
        _addWord(words, start, start + _ms(m.group(2)), rest.substring(m.end, until));
      }
    });

/// LRC with a time before each word (`[00:01.00]<00:01.00>a <00:01.50>b`) and backing
/// vocals in `[bg:…]`. A word lasts until the next one.
List<WordLine> parseWordLrc(String raw) {
  final rows = <(double, String)>[
    for (final l in raw.split('\n'))
      if (_lrcHeader.firstMatch(l.trim()) case final m?)
        if (_time(m.group(1)) case final start?) (start, m.group(2)!),
  ]..sort((a, b) => a.$1.compareTo(b.$1));
  final out = <WordLine>[];
  for (final (i, (start, rest)) in rows.indexed) {
    final last = i + 1 < rows.length ? rows[i + 1].$1 : start + 4;
    List<LyricWord> read(String s) {
      final words = <LyricWord>[];
      final stamps = _lrcStamp.allMatches(s).toList();
      if (stamps.isEmpty) return words;
      _addWord(words, start, _time(stamps.first.group(1))!, s.substring(0, stamps.first.start));
      for (final (j, m) in stamps.indexed) {
        final next = j + 1 < stamps.length ? stamps[j + 1] : null;
        _addWord(
          words,
          _time(m.group(1))!,
          next == null ? last : _time(next.group(1))!,
          s.substring(m.end, next?.start ?? s.length),
        );
      }
      return words;
    }

    final bg = _lrcBg.firstMatch(rest);
    final main = bg == null ? rest : rest.substring(0, bg.start);
    final words = read(main);
    final text = words.isEmpty ? main.trim() : _join(words);
    if (text.isEmpty || isCreditLine(text)) continue;
    out.add(WordLine(
      timeSec: start,
      text: text,
      words: words,
      adlib: bg == null ? const [] : read(bg.group(1)!),
    ));
  }
  return out;
}
