// Runs the whole app on a phone or emulator, with stand-ins for the websites:
//   flutter test integration_test
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:playlist_saver/album_lookup.dart';
import 'package:playlist_saver/controller.dart';
import 'package:playlist_saver/main.dart';
import 'package:playlist_saver/matcher.dart';
import 'package:playlist_saver/models.dart';
import 'package:playlist_saver/playlist_reader.dart';
import 'package:playlist_saver/youtube.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart' show YoutubeExplode;

import 'media.dart';

final run = DateTime.now().millisecondsSinceEpoch; // a new album each run
final artist = 'Test Ártist $run';

Map<String, Object> entry(String title) => {'title': title, 'subtitle': artist, 'duration': 4000};

final web = MockClient((req) async {
  if (req.url.host == 'open.spotify.com') {
    final page = jsonEncode({
      'props': {'pageProps': {'state': {'data': {'entity': {
        'type': 'playlist', 'name': 'My mix',
        'trackList': [entry('First/Song?'), entry('Doubtful'), entry('Missing'), entry('Blocked')],
      }}}}},
    });
    return http.Response.bytes(utf8.encode('<script id="__NEXT_DATA__" type="x">$page</script>'), 200);
  }
  if (req.url.host == 'itunes.apple.com') {
    return http.Response.bytes(
        utf8.encode(jsonEncode({
          'results': [
            {
              'trackName': 'First/Song?', 'artistName': artist, 'collectionName': 'Álbum: One', 'trackTimeMillis': 4000,
              'trackNumber': 7, 'releaseDate': '1999-01-01', 'primaryGenreName': 'Metal',
              'artworkUrl100': 'https://img.test/100x100bb.jpg',
            }
          ]
        })),
        200);
  }
  return http.Response.bytes([...base64Decode(coverJpeg), ...List.filled(1000, 0)], 200);
});

class FakeYouTube extends YouTubeSource {
  FakeYouTube() : super(YoutubeExplode());

  @override
  Future<List<Candidate>> search(Track t) async {
    const d = Duration(seconds: 4);
    if (t.title == 'Missing') return [];
    if (t.title == 'Doubtful') return [Candidate(id: 'b', title: 'Another thing', channel: 'x', duration: d)];
    return rankCandidates(t, [Candidate(id: t.title == 'Blocked' ? 'z' : 'a', title: t.title, channel: artist, duration: d)]);
  }

  @override
  Future<void> download(String id, File file, void Function(double) onProgress, bool Function() cancelled) async {
    if (id == 'z') throw BlockedByYouTube();
    await file.writeAsBytes(base64Decode(fragmentedAudio));
    onProgress(1);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('paste, find, pick, download', (tester) async {
    AppController controller() =>
        AppController(reader: PlaylistReader(web, YoutubeExplode()), youtube: FakeYouTube(), albums: AlbumLookup(web), searchPause: Duration.zero);
    final c = controller();
    await tester.pumpWidget(PlaylistSaverApp(controller: c));
    Future<void> untilIdle() async {
      do {
        await tester.pump(const Duration(milliseconds: 200));
      } while (c.busy);
      await tester.pumpAndSettle();
    }

    await tester.enterText(find.byType(TextField), 'hello');
    await tester.tap(find.text('Find songs'));
    await untilIdle();
    expect(find.textContaining('Paste a playlist link'), findsOneWidget);

    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'https://open.spotify.com/playlist/abc123');
    await tester.pumpAndSettle(); // the keyboard moves the page
    expect(find.text('https://open.spotify.com/playlist/abc123'), findsOneWidget);
    await tester.tap(find.text('Find songs'));
    await untilIdle();
    expect(c.problem, isNull);
    expect(find.text('My mix'), findsOneWidget);
    expect(find.text('4 songs · 2 ready · 1 to check · 1 not found'), findsOneWidget);
    expect(find.text('Download 2 songs'), findsOneWidget, reason: 'doubtful songs are not selected');

    await tester.tap(find.text('Doubtful'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Another thing').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Download 3 songs'));
    await untilIdle();
    expect([for (final i in c.items) '${i.status.name}:${i.message}'], [
      'saved:Music/$artist/1999 - Álbum- One/07 - First-Song.m4a',
      'saved:Music/$artist/Unknown Album/Doubtful.m4a',
      'notFound:',
      'ready:',
    ]);
    expect(c.problem, AppController.blockedText);
    expect(await c.device.exists('Music/$artist/1999 - Álbum- One', '07 - First-Song.m4a'), isTrue);

    // A second run must skip what is already on the phone.
    final again = controller();
    await again.load('https://open.spotify.com/playlist/abc123');
    await again.download();
    expect(again.items.first.status, Status.alreadyThere);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
