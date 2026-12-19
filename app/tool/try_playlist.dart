// Tries the reading, search and download code on a computer, without a phone:
//   dart run tool/try_playlist.dart <playlist link> [songs to search] [songs to download]
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:playlist_saver/album_lookup.dart';
import 'package:playlist_saver/matcher.dart';
import 'package:playlist_saver/playlist_reader.dart';
import 'package:playlist_saver/youtube.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart' show YoutubeExplode;

Future<void> main(List<String> args) async {
  final client = http.Client(), yt = YoutubeExplode();
  final source = YouTubeSource(yt), albums = AlbumLookup(client);
  final p = await PlaylistReader(client, yt).read(args[0]);
  print('${p.name}: ${p.tracks.length} songs, may be cut: ${p.mayBeCut}');
  var left = args.length > 2 ? int.parse(args[2]) : 0;
  try {
    for (final t in p.tracks.take(args.length > 1 ? int.parse(args[1]) : 10)) {
      final found = t.videoId == null ? await source.search(t) : null;
      final best = found?.firstOrNull;
      final sure = t.videoId != null || (best != null && isConfident(t, best));
      final album = await albums.find(t);
      print('${sure ? 'ok   ' : 'CHECK'} ${t.artist} - ${t.title} (${t.duration}) => '
          '${best?.title ?? t.videoId} | ${best?.channel} (${best?.duration}) => ${targetPath(t, album)}');
      if (sure && left-- > 0) {
        final f = File('${Directory.systemTemp.path}/${t.videoId ?? best!.id}.part');
        await source.download(t.videoId ?? best!.id, f, (_) {}, () => false);
        print('      downloaded ${f.lengthSync()} bytes: ${f.path}');
      }
    }
  } on BlockedByYouTube {
    print('YouTube asks for a bot check: stopping.');
  } on SongError catch (e) {
    print('ERROR ${e.message}');
  }
  yt.close();
  client.close();
}
