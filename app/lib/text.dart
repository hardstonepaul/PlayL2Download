const _from = 'àáâãäåçèéêëìíîïñòóôõöøùúûüýÿāăąćĉċčďđēĕėęěĝğġģĥħĩīĭįıĵķĺļľŀłńņňōŏőŕŗřśŝşšţťŧũūŭůűųŵŷźżžơưǎǐǒǔǖǘǚǜǟǡǧǩǫǭǰǵǹǻȁȃȅȇȉȋȍȏȑȓȕȗșțȟȧȩȫȭȯȱȳ';
const _to = 'aaaaaaceeeeiiiinoooooouuuuyyaaaccccddeeeeegggghhiiiiijklllllnnnooorrrsssstttuuuuuuwyzzzouaiouuuuuaagkoojgnaaaeeiioorruusthaeooooy';
const _multi = {'æ': 'ae', 'œ': 'oe', 'ß': 'ss', 'ð': 'd', 'þ': 'th'};

/// Lower case, without accents, with everything but letters and digits as a space.
String norm(String? text) {
  final out = StringBuffer();
  for (final rune in (text ?? '').toLowerCase().runes) {
    final ch = String.fromCharCode(rune);
    if (rune >= 0x300 && rune <= 0x36f) continue; // combining accents
    final i = _from.indexOf(ch);
    out.write(i >= 0 ? _to[i] : (_multi[ch] ?? ch));
  }
  return out
      .toString()
      .replaceAll(RegExp(r"['’`]"), '')
      .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
      .trim();
}

/// Title without "(feat. X)", "[Remastered]", "- 2015 Remaster" and similar.
String coreTitle(String title) {
  final t = title
      .replaceAll(RegExp(r'\s*[\(\[][^\)\]]*[\)\]]'), '')
      .replaceAll(RegExp(r'\s+-\s+[^-]*\b(remaster(ed)?|version|edit|mono|stereo|studio)\b.*$', caseSensitive: false), '')
      .trim();
  return t.isEmpty ? title.trim() : t;
}

/// Makes a string safe as a file or folder name.
String cleanName(String? name, [String fallback = '']) {
  var s = (name ?? '')
      .replaceAll(RegExp(r'[/\\:]'), '-')
      .replaceAll(RegExp(r'[?*"<>|\x00-\x1f]'), '')
      .replaceAll(RegExp(r'\s+'), ' ');
  s = _trimDots(s);
  if (s.runes.length > 80) s = _trimDots(String.fromCharCodes(s.runes.take(80)));
  return s.isEmpty ? fallback : s;
}

String _trimDots(String s) => s.replaceAll(RegExp(r'^[ .]+|[ .]+$'), '');
