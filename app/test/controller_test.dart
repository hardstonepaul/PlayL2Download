import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:http/http.dart' as http;
import 'package:playlist_saver/controller.dart';
import 'package:playlist_saver/models.dart';
import 'package:playlist_saver/playlist_reader.dart';
import 'package:playlist_saver/youtube.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart' show YoutubeExplode;

class _Reader extends PlaylistReader {
  _Reader() : super(MockClient((_) async => http.Response('', 404)), YoutubeExplode());
  @override
  Future<Playlist> read(String text) async => Playlist('p', [
        for (final t in ['a1', 'b2', 'c3', 'd4']) Track(artist: 'Band', title: t, duration: const Duration(minutes: 3))
      ]);
}

class _YouTube extends YouTubeSource {
  _YouTube() : super(YoutubeExplode());
  bool blocked = true;
  final asked = <String>[];
  @override
  Future<List<Candidate>> search(Track t) async {
    asked.add(t.title);
    if (blocked && t.title == 'b2') throw SongError('No connection');
    if (blocked && t.title == 'c3') throw BlockedByYouTube();
    return [Candidate(id: t.title, title: t.title, channel: 'Band', duration: t.duration)];
  }
}

void main() {
  test('a block stops the search, and the rest can be searched later', () async {
    final yt = _YouTube();
    final c = AppController(reader: _Reader(), youtube: yt, searchPause: Duration.zero);
    await c.load('x');
    expect([for (final i in c.items) i.status], [Status.ready, Status.failed, Status.waiting, Status.waiting]);
    expect((c.problem, c.unsearched, c.queue.length, c.busy), (AppController.blockedText, 3, 1, false));
    expect(yt.asked, ['a1', 'b2', 'c3'], reason: 'nothing is asked after the block');

    yt.blocked = false;
    await c.continueSearch();
    expect((c.problem, c.unsearched, c.queue.length), (null, 0, 4));
  });
}
