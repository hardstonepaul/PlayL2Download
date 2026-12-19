import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:youtube_explode_dart/youtube_explode_dart.dart' show YoutubeExplode;

import 'album_lookup.dart';
import 'device.dart';
import 'matcher.dart';
import 'models.dart';
import 'mp4_tags.dart';
import 'playlist_reader.dart';
import 'youtube.dart';

enum Phase { idle, reading, searching, ready, downloading }

class AppController extends ChangeNotifier {
  AppController({
    PlaylistReader? reader,
    YouTubeSource? youtube,
    AlbumLookup? albums,
    Device? device,
    this.searchPause = const Duration(seconds: 1),
  }) {
    final client = http.Client(), yt = YoutubeExplode();
    this.reader = reader ?? PlaylistReader(client, yt);
    this.youtube = youtube ?? YouTubeSource(yt);
    this.albums = albums ?? AlbumLookup(client);
    this.device = device ?? Device();
  }

  late final PlaylistReader reader;
  late final YouTubeSource youtube;
  late final AlbumLookup albums;
  late final Device device;

  /// Searching faster than this gets the connection refused by YouTube.
  final Duration searchPause;

  static const blockedText = 'YouTube is refusing requests right now. Wait a few hours, then press the button again: '
      'songs already saved are skipped.';

  Phase phase = Phase.idle;
  String playlistName = '';
  bool mayBeCut = false;
  String? problem;
  List<Item> items = [];
  bool _stop = false;

  bool get busy => phase == Phase.reading || phase == Phase.searching || phase == Phase.downloading;
  List<Item> get queue => items.where((i) => i.selected && i.chosen != null && !i.isDone).toList();
  int count(Status s) => items.where((i) => i.status == s).length;
  int get saved => items.where((i) => i.isDone).length;
  int get unsearched => items.where(_needsSearch).length;
  static bool _needsSearch(Item i) => i.status == Status.waiting || (i.status == Status.failed && i.chosen == null);
  bool get stopping => _stop && busy;

  void stop() {
    _stop = true;
    notifyListeners();
  }

  Future<void> load(String link) async {
    if (busy) return;
    _start(Phase.reading);
    items = [];
    playlistName = '';
    mayBeCut = false;
    notifyListeners();
    try {
      final p = await reader.read(link);
      playlistName = p.name;
      mayBeCut = p.mayBeCut;
      items = [for (final t in p.tracks) Item(t)];
    } on LinkError catch (e) {
      problem = e.message;
    } catch (_) {
      problem = 'Could not open the link. Check your connection and try again.';
    }
    if (items.isEmpty) return _finish(Phase.idle);
    await _search();
  }

  Future<void> continueSearch() async {
    if (busy) return;
    _start(Phase.searching);
    await _search();
  }

  Future<void> _search() async {
    phase = Phase.searching;
    notifyListeners();
    for (final item in items.where(_needsSearch).toList()) {
      if (_stop) break;
      await _findSong(item);
      notifyListeners();
      if (item.track.videoId == null && !_stop) await Future<void>.delayed(searchPause);
    }
    _finish(Phase.ready);
  }

  Future<void> _findSong(Item item) async {
    final t = item.track;
    if (t.videoId != null) {
      return choose(item, Candidate(id: t.videoId!, title: t.title, channel: t.artist, duration: t.duration));
    }
    item.status = Status.searching;
    notifyListeners();
    try {
      item.candidates = await youtube.search(t);
      if (item.candidates.isEmpty) {
        item.status = Status.notFound;
        return;
      }
      item.chosen = item.candidates.first;
      item.selected = isConfident(t, item.chosen!);
      item.status = item.selected ? Status.ready : Status.doubtful;
    } on BlockedByYouTube {
      item.status = Status.waiting;
      problem = blockedText;
      _stop = true;
    } on SongError catch (e) {
      item
        ..status = Status.failed
        ..message = e.message;
    }
  }

  /// The user picked this result, so it counts as right.
  void choose(Item item, Candidate c) {
    item
      ..chosen = c
      ..selected = true
      ..message = ''
      ..status = Status.ready;
    notifyListeners();
  }

  void toggle(Item item, bool on) {
    item.selected = on;
    notifyListeners();
  }

  Future<void> download() async {
    if (busy || queue.isEmpty) return;
    _start(Phase.downloading);
    final list = queue;
    try {
      await device.askPermissions();
      final tmp = await device.cacheDir();
      for (var i = 0; i < list.length && !_stop; i++) {
        await device.keepAlive('Song ${i + 1} of ${list.length}');
        await _save(list[i], tmp);
        notifyListeners();
      }
    } catch (e) {
      problem = 'The download stopped: $e';
    } finally {
      await device.release().catchError((_) {});
      _finish(Phase.ready);
    }
  }

  Future<void> _save(Item item, String tmp) async {
    final t = item.track, id = item.chosen!.id;
    final raw = File('$tmp/$id.part'), plain = File('$tmp/$id.m4a');
    item
      ..status = Status.downloading
      ..progress = 0
      ..message = '';
    notifyListeners();
    try {
      final album = await albums.find(t);
      final (folder, name) = targetPath(t, album);
      if (await device.exists(folder, name)) {
        item.status = Status.alreadyThere;
        return;
      }
      var shown = 0.0;
      await youtube.download(id, raw, (p) {
        item.progress = p;
        if (p - shown > .02) {
          shown = p;
          notifyListeners();
        }
      }, () => _stop);
      await device.remux(raw.path, plain.path);
      final cover = await albums.cover(album?.coverUrl);
      await plain.writeAsBytes(writeMp4Tags(
        await plain.readAsBytes(),
        title: t.title,
        artist: t.artist,
        album: album?.album ?? '',
        year: album?.year ?? '',
        genre: album?.genre ?? '',
        track: album?.track,
        comment: 'https://www.youtube.com/watch?v=$id',
        jpegCover: cover,
      ));
      await device.save(plain.path, folder, name);
      item
        ..status = Status.saved
        ..message = '$folder/$name';
    } on BlockedByYouTube {
      item.status = Status.ready;
      problem = blockedText;
      _stop = true;
    } on SongError catch (e) {
      item
        ..status = _stop ? Status.ready : Status.failed
        ..message = _stop ? '' : e.message;
    } catch (e) {
      item
        ..status = Status.failed
        ..message = 'Could not save: $e';
    } finally {
      for (final f in [raw, plain]) {
        if (f.existsSync()) f.deleteSync();
      }
    }
  }

  void _start(Phase p) {
    phase = p;
    problem = null;
    _stop = false;
    notifyListeners();
  }

  void _finish(Phase p) {
    phase = p;
    _stop = false;
    notifyListeners();
  }
}
