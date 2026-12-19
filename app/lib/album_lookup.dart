import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'matcher.dart';
import 'models.dart';
import 'text.dart';

/// Finds album, year, track number and cover through Apple's public search.
class AlbumLookup {
  AlbumLookup(this._http);

  final http.Client _http;
  DateTime _last = DateTime(2000);

  Future<AlbumInfo?> find(Track t) async {
    // Apple allows about 20 searches a minute.
    final wait = const Duration(seconds: 3) - DateTime.now().difference(_last);
    if (!wait.isNegative) await Future<void>.delayed(wait);
    _last = DateTime.now();
    try {
      final res = await _http
          .get(Uri.https('itunes.apple.com', '/search',
              {'term': '${t.artist} ${coreTitle(t.title)}', 'entity': 'song', 'limit': '25'}))
          .timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) return null;
      return pick(t, (jsonDecode(utf8.decode(res.bodyBytes))['results'] as List).cast<Map<String, dynamic>>());
    } catch (_) {
      return null; // the song is still saved, only without album details
    }
  }

  static AlbumInfo? pick(Track t, List<Map<String, dynamic>> results) {
    final want = norm(coreTitle(t.title)), artist = norm(t.artist);
    Map<String, dynamic>? best;
    var bestScore = 99;
    for (final r in results) {
      final name = '${r['trackName'] ?? ''}', by = norm('${r['artistName'] ?? ''}');
      if (norm(coreTitle(name)) != want) continue;
      if (by != artist && !' $by '.contains(' $artist ') && !' $artist '.contains(' $by ')) continue;
      if (isOffVersion(t.title, name)) continue;
      final ms = r['trackTimeMillis'];
      final length = t.duration == null || ms is! num ? 1 : lengthRank(t.duration, Duration(milliseconds: ms.round()));
      if (length == 2) continue;
      final album = norm('${r['collectionName'] ?? ''}');
      final compilation = norm('${r['collectionArtistName'] ?? ''}').contains('various') ||
          RegExp(r'\b(greatest|hits|best of|collection|anthology|essential|live|playlist|now thats)\b').hasMatch(album);
      final single = album.endsWith(' single');
      final score = (compilation ? 4 : 0) + (single ? 2 : 0) + length;
      if (score < bestScore) (best, bestScore) = (r, score);
    }
    if (best == null || '${best['collectionName'] ?? ''}'.isEmpty) return null;
    final date = '${best['releaseDate'] ?? ''}';
    return AlbumInfo(
      album: '${best['collectionName']}',
      year: date.length >= 4 ? date.substring(0, 4) : '',
      track: (best['trackNumber'] as num?)?.toInt(),
      genre: '${best['primaryGenreName'] ?? ''}',
      coverUrl: (best['artworkUrl100'] as String?)?.replaceFirst('100x100bb', '600x600bb'),
    );
  }

  Future<Uint8List?> cover(String? url) async {
    if (url == null) return null;
    try {
      final res = await _http.get(Uri.parse(url)).timeout(const Duration(seconds: 20));
      final b = res.bodyBytes;
      return res.statusCode == 200 && b.length > 1000 && b[0] == 0xff && b[1] == 0xd8 ? b : null;
    } catch (_) {
      return null;
    }
  }
}

/// "Music/Artist/2004 - Album" and "03 - Song.m4a", the same layout as download.py.
(String, String) targetPath(Track t, AlbumInfo? a) {
  final artist = cleanName(t.artist, 'Unknown Artist');
  final title = cleanName(t.title, 'Unknown Title');
  if (a == null) return ('Music/$artist/Unknown Album', '$title.m4a');
  final album = cleanName(a.album, 'Unknown Album');
  final folder = a.year.isEmpty ? album : '${a.year} - $album';
  final number = a.track == null ? '' : '${a.track.toString().padLeft(2, '0')} - ';
  return ('Music/$artist/$folder', '$number$title.m4a');
}
