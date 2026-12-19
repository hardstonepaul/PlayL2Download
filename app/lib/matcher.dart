import 'models.dart';
import 'text.dart';

/// Words that mark a video as something other than the original recording.
/// Only counted against a result when the track's own title lacks the word.
const _offWords = [
  'cover', 'karaoke', 'reaction', 'tutorial', 'lesson', 'instrumental', 'remix', '8d',
  'slowed', 'nightcore', 'tribute', 'live', 'revisited', 'mashup', 'sped',
];

/// 0 = same length, 1 = close, 2 = different or unknown.
int lengthRank(Duration? want, Duration? got) {
  if (want == null || got == null) return 2;
  final w = want.inMilliseconds / 1000, diff = (got - want).inMilliseconds.abs() / 1000;
  if (diff <= (w * 0.03 > 5 ? w * 0.03 : 5)) return 0;
  if (diff <= (w * 0.10 > 20 ? w * 0.10 : 20)) return 1;
  return 2;
}

bool titleMatches(String track, String video) {
  final words = norm(coreTitle(track)).split(' ').where((w) => w.isNotEmpty).toList();
  if (words.isEmpty) return false;
  final v = norm(video), videoWords = v.split(' ').toSet(), squeezed = v.replaceAll(' ', '');
  // Chinese, Japanese and Korean titles are not split by spaces.
  final found = words.where((w) => videoWords.contains(w) || (!_latin(w) && squeezed.contains(w))).length;
  return found / words.length >= 0.6;
}

bool _latin(String w) => RegExp(r'^[a-z0-9]+$').hasMatch(w);

bool artistMatches(String artist, Candidate c) {
  var a = norm(artist).replaceAll(' ', '');
  if (a.startsWith('the') && a.length > 5) a = a.substring(3);
  if (a.isEmpty) return false;
  return norm('${c.title} ${c.channel}').replaceAll(' ', '').contains(a);
}

bool isOffVersion(String track, String video) {
  final t = norm(track).split(' '), v = norm(video).split(' ');
  return _offWords.any((w) => v.contains(w) && !t.contains(w));
}

int _sourceRank(String artist, String channel) {
  if (channel.endsWith(' - Topic')) return 0;
  final c = norm(channel), a = norm(artist);
  if (c.replaceAll(' ', '').contains('vevo')) return 1;
  if (a.length >= 3 && (c == a || c.startsWith('$a ') || c.endsWith(' $a'))) return 1;
  return 2;
}

/// True when the result can be downloaded without asking: the right length,
/// title and artist, and not a live take or a cover.
bool isConfident(Track t, Candidate c) =>
    lengthRank(t.duration, c.duration) < 2 &&
    titleMatches(t.title, c.title) &&
    artistMatches(t.artist, c) &&
    !isOffVersion(t.title, c.title);

/// Best result first: right length, right song, original version, official upload.
List<Candidate> rankCandidates(Track t, List<Candidate> found) {
  final order = {for (var i = 0; i < found.length; i++) found[i]: i};
  List<num> key(Candidate c) => [
        isConfident(t, c) ? 0 : 1,
        titleMatches(t.title, c.title) ? 0 : 1,
        artistMatches(t.artist, c) ? 0 : 1,
        lengthRank(t.duration, c.duration),
        isOffVersion(t.title, c.title) ? 1 : 0,
        _sourceRank(t.artist, c.channel),
        order[c]!,
      ];
  return [...found]..sort((x, y) {
      final a = key(x), b = key(y);
      for (var i = 0; i < a.length; i++) {
        final d = a[i].compareTo(b[i]);
        if (d != 0) return d;
      }
      return 0;
    });
}
