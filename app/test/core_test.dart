import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:playlist_saver/album_lookup.dart';
import 'package:playlist_saver/matcher.dart';
import 'package:playlist_saver/models.dart';
import 'package:playlist_saver/mp4_tags.dart';
import 'package:playlist_saver/playlist_reader.dart';
import 'package:playlist_saver/text.dart';

Track song(String artist, String title, int seconds) =>
    Track(artist: artist, title: title, duration: Duration(seconds: seconds));
Candidate video(String title, String channel, int seconds) =>
    Candidate(id: title, title: title, channel: channel, duration: Duration(seconds: seconds));

void main() {
  test('names are compared without accents or punctuation', () {
    expect(norm('Sólstafir – Ótta'), 'solstafir otta');
    expect(norm('Novæ'), 'novae');
    expect(norm('Żółć Şehir'), 'zolc sehir');
    expect(norm("Don't Fall"), 'dont fall');
    expect(norm('思念主题曲'), '思念主题曲');
  });

  test('file names are safe', () {
    expect(cleanName('AC/DC: Live?'), 'AC-DC- Live');
    expect(cleanName('...', 'x'), 'x');
    expect(cleanName('R.I.P.'), 'R.I.P');
  });

  group('matching', () {
    test('accepts the official song', () {
      expect(isConfident(song('Papa Roach', 'Last Resort', 200), video('Last Resort', 'Papa Roach', 200)), isTrue);
      expect(
          isConfident(song('Iron Maiden', 'The Wicker Man - 2015 Remaster', 276),
              video('The Wicker Man', 'Iron Maiden - Topic', 276)),
          isTrue);
      expect(isConfident(song('皮痛', '思念', 200), video('皮痛 - 思念', 'x', 201)), isTrue);
    });
    test('does not accept other songs, live takes or full albums', () {
      expect(
          isConfident(song('Asesino', 'El Patron Mando', 234), video('Cien Por Uno - Los Tucanes De Tijuana', 'x', 228)),
          isFalse);
      expect(isConfident(song('Jinjer', 'Pisces', 305), video('JINJER - Pisces (Live Session)', 'Napalm Records', 306)),
          isFalse);
      expect(
          isConfident(song('Nausea', 'Blackened Dove', 174), video('NAUSEA - Extinction [FULL ALBUM]', 'x', 2412)),
          isFalse);
      expect(isConfident(song('Overkill', 'No Feelings', 180), video('SEX PISTOLS - NO FEELINGS', 'x', 181)), isFalse);
    });
    test('a live title may match a live video', () {
      expect(isConfident(song('Ghost', 'Cirice (Live)', 300), video('Ghost - Cirice (Live)', 'x', 300)), isTrue);
    });
    test('puts the right version first', () {
      final best = rankCandidates(song('Jinjer', 'Pisces', 305), [
        video('JINJER - Pisces (Live Session)', 'Jinjer', 306),
        video('JINJER - Pisces', 'fan', 306),
      ]).first;
      expect(best.channel, 'fan');
    });
  });

  group('links', () {
    test('Spotify', () {
      const id = '3rYZnc8I3Oahit6Qu3a2id';
      for (final l in [
        'https://open.spotify.com/embed/playlist/$id?utm_source=oembed',
        'https://open.spotify.com/intl-es/playlist/$id?si=1',
        'spotify:playlist:$id',
      ]) {
        expect(PlaylistReader.spotifyId(l), ('playlist', id));
      }
    });
    test('YouTube', () {
      expect(PlaylistReader.youtubeListId('https://music.youtube.com/playlist?list=PLabc&si=1'), 'PLabc');
      expect(PlaylistReader.youtubeListId('https://www.youtube.com/watch?v=a&list=PLx'), 'PLx');
      expect(PlaylistReader.youtubeListId('https://music.youtube.com/search?q=playlist'), isNull);
    });
    test('video titles are split into artist and song', () {
      expect(PlaylistReader.splitVideoTitle('Gojira - Stranded [OFFICIAL VIDEO]', 'Gojira'), ('Gojira', 'Stranded'));
      expect(PlaylistReader.splitVideoTitle('Ótta', 'Sólstafir - Topic'), ('Sólstafir', 'Ótta'));
    });
  });

  test('reads the Spotify page', () {
    final entity = {
      'type': 'playlist',
      'name': 'Mix',
      'trackList': [
        {'title': 'Road of Resistance', 'subtitle': 'BABYMETAL,\u00a0Herman Li', 'duration': 316800}
      ],
    };
    final page = jsonEncode({
      'props': {
        'pageProps': {
          'state': {
            'data': {'entity': entity}
          }
        }
      }
    });
    final p = PlaylistReader.parseSpotify('<script id="__NEXT_DATA__" type="application/json">$page</script>');
    expect((p.name, p.mayBeCut), ('Mix', false));
    expect((p.tracks.single.artist, p.tracks.single.duration!.inSeconds), ('BABYMETAL', 316));
    expect(() => PlaylistReader.parseSpotify('<html>'), throwsA(isA<LinkError>()));
  });

  test('prefers the original album over hits and singles', () {
    Map<String, dynamic> r(String album, [String by = 'Opeth']) => {
          'trackName': 'Ghost of Perdition',
          'artistName': by,
          'collectionName': album,
          'trackTimeMillis': 629000,
          'trackNumber': 1,
          'releaseDate': '2005-08-30T07:00:00Z',
          'artworkUrl100': 'x/100x100bb.jpg',
        };
    final t = song('Opeth', 'Ghost of Perdition', 629);
    final a = AlbumLookup.pick(t, [r('Best of Opeth'), r('Other', 'Someone'), r('Ghost Reveries')]);
    expect((a!.album, a.year, a.coverUrl), ('Ghost Reveries', '2005', 'x/600x600bb.jpg'));
    expect(targetPath(t, a), ('Music/Opeth/2005 - Ghost Reveries', '01 - Ghost of Perdition.m4a'));
    expect(targetPath(t, null), ('Music/Opeth/Unknown Album', 'Ghost of Perdition.m4a'));
  });

  group('tags', () {
    // Real files made by ffmpeg, with the header before and after the audio.
    for (final layout in ['faststart', 'default']) {
      test('are readable and leave the audio alone ($layout)', () {
        final dir = Directory.systemTemp.createTempSync('tags');
        addTearDown(() => dir.deleteSync(recursive: true));
        final src = '${dir.path}/a.m4a', dst = '${dir.path}/b.m4a', jpg = '${dir.path}/c.jpg';
        void run(String exe, List<String> args) {
          final r = Process.runSync(exe, args);
          if (r.exitCode != 0) fail('$exe: ${r.stderr}');
        }

        run('ffmpeg', [
          ...['-v', 'error', '-f', 'lavfi', '-i', 'sine=d=3', '-c:a', 'aac'],
          if (layout == 'faststart') ...['-movflags', '+faststart'],
          src,
        ]);
        run('ffmpeg', ['-v', 'error', '-f', 'lavfi', '-i', 'color=red:s=64x64', '-frames:v', '1', jpg]);
        File(dst).writeAsBytesSync(writeMp4Tags(File(src).readAsBytesSync(),
            title: 'Ótta',
            artist: '皮痛',
            album: 'Álbum',
            year: '2014',
            genre: 'Metal',
            track: 300,
            comment: 'hi',
            jpegCover: File(jpg).readAsBytesSync()));

        String md5(String f) =>
            '${Process.runSync('ffmpeg', ['-v', 'error', '-i', f, '-map', '0:a', '-f', 'md5', '-']).stdout}';
        expect(md5(dst), startsWith('MD5='));
        expect(md5(dst), md5(src));
        final probe = Process.runSync(
            'ffprobe', ['-v', 'error', '-show_streams', '-show_format', '-of', 'json', dst],
            stdoutEncoding: utf8);
        expect('${probe.stderr}', isEmpty);
        final j = jsonDecode('${probe.stdout}'), tags = j['format']['tags'];
        expect([
          for (final k in ['title', 'artist', 'album_artist', 'album', 'date', 'genre', 'track', 'comment']) tags[k]
        ], [
          ...['Ótta', '皮痛', '皮痛', 'Álbum', '2014', 'Metal', '300', 'hi']
        ]);
        expect((j['streams'] as List).map((s) => s['codec_type']), containsAll(['audio', 'video']));
      });
    }
    test('damaged files are refused', () {
      expect(() => writeMp4Tags(Uint8List(100), title: 'a', artist: 'b'), throwsFormatException);
    });
  });
}
