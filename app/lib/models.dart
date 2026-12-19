/// A song as listed in the pasted playlist.
class Track {
  Track({required this.artist, required this.title, this.duration, this.videoId});

  final String artist;
  final String title;
  final Duration? duration;

  /// Set when the playlist itself is on YouTube, so no search is needed.
  final String? videoId;
}

class Playlist {
  Playlist(this.name, this.tracks, {this.mayBeCut = false});

  final String name;
  final List<Track> tracks;

  /// Spotify's public page shows 100 songs at most.
  final bool mayBeCut;
}

/// One YouTube result for a track.
class Candidate {
  Candidate({required this.id, required this.title, required this.channel, this.duration});

  final String id;
  final String title;
  final String channel;
  final Duration? duration;
}

/// Album details used for the tags and the folder.
class AlbumInfo {
  AlbumInfo({required this.album, this.year = '', this.track, this.genre = '', this.coverUrl});

  final String album;
  final String year;
  final int? track;
  final String genre;
  final String? coverUrl;
}

enum Status { waiting, searching, ready, doubtful, notFound, downloading, saved, alreadyThere, failed }

/// A track plus everything the app knows about it so far.
class Item {
  Item(this.track);

  final Track track;
  Status status = Status.waiting;
  List<Candidate> candidates = [];
  Candidate? chosen;
  bool selected = false;
  double progress = 0;
  String message = '';

  bool get isDone => status == Status.saved || status == Status.alreadyThere;
}
