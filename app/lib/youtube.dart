import 'dart:io';

import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import 'matcher.dart';
import 'models.dart';

/// YouTube wants proof that a person is there. The app stops instead of
/// working around it.
class BlockedByYouTube implements Exception {}

class SongError implements Exception {
  SongError(this.message);
  final String message;
}

class YouTubeSource {
  YouTubeSource(this._yt);

  final YoutubeExplode _yt;

  Future<List<Candidate>> search(Track t) async {
    final found = await _guard(() => _yt.search.search('${t.artist} - ${t.title}'));
    return rankCandidates(t, [
      for (final v in found.where((v) => !v.isLive).take(10))
        Candidate(id: v.id.value, title: v.title, channel: v.author, duration: v.duration),
    ]);
  }

  /// Saves the best AAC audio of a video to [file].
  Future<void> download(String videoId, File file, void Function(double) onProgress, bool Function() cancelled) =>
      _guard(() async {
        final manifest = await _manifest(videoId);
        final aac = manifest.audioOnly.where((s) => s.container == StreamContainer.mp4 && s.audioCodec.startsWith('mp4a')).toList()
          ..sort((a, b) => b.bitrate.compareTo(a.bitrate));
        if (aac.isEmpty) throw SongError('No audio available for this video');
        final info = aac.first, total = info.size.totalBytes, out = file.openWrite();
        var got = 0;
        try {
          await for (final chunk in _yt.videos.streams.get(info).timeout(const Duration(seconds: 45))) {
            if (cancelled()) throw SongError('Stopped');
            out.add(chunk);
            got += chunk.length;
            onProgress(got / total);
          }
        } finally {
          await out.close();
        }
        if (got != total) throw SongError('The download was cut off');
      });

  /// The library reports a bot check on the video page as "unavailable". Asking
  /// again without that page gives YouTube's real reason.
  Future<StreamManifest> _manifest(String id) async {
    try {
      return await _yt.videos.streams.getManifest(id);
    } on VideoUnavailableException {
      return _yt.videos.streams.getManifest(id, ytClients: [YoutubeApiClient.androidVr], requireWatchPage: false);
    }
  }

  Future<T> _guard<T>(Future<T> Function() run) async {
    try {
      return await run();
    } on SongError {
      rethrow;
    } on RequestLimitExceededException {
      throw BlockedByYouTube();
    } catch (e) {
      final s = '$e'.toLowerCase();
      // Too many searches end in an endless redirect to Google's abuse page.
      if (s.contains('not a bot') || s.contains('google_abuse') || s.contains('redirect limit')) throw BlockedByYouTube();
      if (s.contains('confirm your age')) throw SongError('Age-restricted video');
      if (e is SocketException || s.contains('socketexception') || s.contains('timeout')) {
        throw SongError('No connection');
      }
      if (e is VideoUnavailableException || e is VideoUnplayableException) throw SongError('Video not available');
      throw SongError('YouTube error: ${'$e'.split('\n').first}');
    }
  }
}
