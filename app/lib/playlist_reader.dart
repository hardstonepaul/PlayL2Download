import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:youtube_explode_dart/youtube_explode_dart.dart' as yt;

import 'models.dart';

class LinkError implements Exception {
  LinkError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Reads public Spotify, YouTube and YouTube Music playlists. No account needed.
class PlaylistReader {
  PlaylistReader(this._http, this._yt);

  final http.Client _http;
  final yt.YoutubeExplode _yt;

  Future<Playlist> read(String text) async {
    var link = RegExp(r'(https?://|spotify:)\S+').firstMatch(text)?[0];
    if (link == null) throw LinkError('Paste a playlist link from Spotify, YouTube or YouTube Music.');
    if (link.contains('spotify.link/')) link = await _redirect(link);

    final spotify = spotifyId(link);
    if (spotify != null) return _spotify(spotify.$1, spotify.$2);

    final list = youtubeListId(link);
    if (list != null) return _youtube(list);

    if (link.contains('youtu')) {
      throw LinkError('This YouTube link is not a playlist. Open the playlist, tap Share, and copy that link.');
    }
    throw LinkError('This link is not supported. Use a Spotify, YouTube or YouTube Music playlist.');
  }

  static (String, String)? spotifyId(String link) {
    final m = RegExp(r'spotify(?:\.com)?[:/](?:intl-[a-z-]+/)?(?:embed/)?(playlist|album)[:/]([A-Za-z0-9]+)').firstMatch(link);
    return m == null ? null : (m[1]!, m[2]!);
  }

  static String? youtubeListId(String link) {
    final uri = Uri.tryParse(link);
    if (uri == null || !(uri.host.endsWith('youtube.com') || uri.host == 'youtu.be')) return null;
    final id = uri.queryParameters['list'];
    return id == null || id.isEmpty ? null : id;
  }

  Future<String> _redirect(String link) async {
    final req = http.Request('GET', Uri.parse(link))..followRedirects = false;
    final res = await _http.send(req).timeout(const Duration(seconds: 20));
    await res.stream.drain<void>();
    return res.headers['location'] ?? link;
  }

  Future<Playlist> _spotify(String kind, String id) async {
    final res = await _http.get(Uri.parse('https://open.spotify.com/embed/$kind/$id'),
        headers: {'User-Agent': 'Mozilla/5.0'}).timeout(const Duration(seconds: 30));
    if (res.statusCode != 200) throw LinkError('Spotify answered with error ${res.statusCode}.');
    return parseSpotify(utf8.decode(res.bodyBytes));
  }

  static Playlist parseSpotify(String html) {
    final json = RegExp(r'<script id="__NEXT_DATA__"[^>]*>(.*?)</script>', dotAll: true).firstMatch(html)?[1];
    dynamic entity;
    if (json != null) {
      try {
        entity = jsonDecode(json)['props']['pageProps']['state']['data']['entity'];
      } catch (_) {/* handled below */}
    }
    final list = entity is Map ? entity['trackList'] : null;
    if (list is! List || list.isEmpty) {
      throw LinkError('Could not read this Spotify playlist. It may be private or empty.');
    }
    final tracks = [
      for (final t in list)
        Track(
          // Several artists are joined by a comma and a no-break space.
          artist: '${t['subtitle'] ?? ''}'.split(',\u00a0').first.replaceAll('\u00a0', ' ').trim(),
          title: '${t['title'] ?? ''}'.trim(),
          duration: t['duration'] is num ? Duration(milliseconds: (t['duration'] as num).round()) : null,
        )
    ];
    return Playlist('${entity['name'] ?? 'Spotify playlist'}', tracks,
        mayBeCut: entity['type'] == 'playlist' && tracks.length >= 100);
  }

  Future<Playlist> _youtube(String id) async {
    final info = await _yt.playlists.get(id);
    final tracks = <Track>[];
    await for (final v in _yt.playlists.getVideos(id)) {
      final (artist, title) = splitVideoTitle(v.title, v.author);
      tracks.add(Track(artist: artist, title: title, duration: v.duration, videoId: v.id.value));
    }
    if (tracks.isEmpty) throw LinkError('Could not read this YouTube playlist. It may be private or empty.');
    return Playlist(info.title.isEmpty ? 'YouTube playlist' : info.title, tracks);
  }

  /// "Artist - Song (Official Video)" -> (Artist, Song)
  static (String, String) splitVideoTitle(String title, String author) {
    final clean = title
        .replaceAll(
            RegExp(r'\s*[\(\[][^\)\]]*\b(official|video|audio|lyrics?|visuali[sz]er|hd|hq|4k|oficial|letra)\b[^\)\]]*[\)\]]',
                caseSensitive: false),
            '')
        .trim();
    if (author.endsWith(' - Topic')) return (author.substring(0, author.length - 8), clean);
    final m = RegExp(r'^(.+?)\s+[-–—]\s+(.+)$').firstMatch(clean);
    if (m != null) return (m[1]!.trim(), m[2]!.replaceAll(RegExp(r'^["“]|["”]$'), '').trim());
    return (author.replaceAll(RegExp(r'\s*(VEVO|Official)$', caseSensitive: false), '').trim(), clean);
  }
}
